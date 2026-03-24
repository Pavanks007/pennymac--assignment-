##############################################################
# main.tf — EC2 Snapshot Cleanup Lambda Infrastructure
# Author: Pavan Kumar S
##############################################################

terraform {
  required_version = ">= 1.3.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

########################################
# VPC
########################################
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name        = "${var.project_name}-vpc"
    Project     = var.project_name
    ManagedBy   = "Terraform"
  }
}

########################################
# Private Subnet
########################################
resource "aws_subnet" "private" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = var.private_subnet_cidr
  availability_zone = "${var.aws_region}a"

  tags = {
    Name      = "${var.project_name}-private-subnet"
    Project   = var.project_name
    ManagedBy = "Terraform"
  }
}

########################################
# VPC Endpoints (Lambda in private subnet
# needs EC2 API access without NAT)
########################################
resource "aws_vpc_endpoint" "ec2" {
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.aws_region}.ec2"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [aws_subnet.private.id]
  security_group_ids  = [aws_security_group.lambda_sg.id]
  private_dns_enabled = true

  tags = {
    Name    = "${var.project_name}-ec2-endpoint"
    Project = var.project_name
  }
}

resource "aws_vpc_endpoint" "logs" {
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.aws_region}.logs"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [aws_subnet.private.id]
  security_group_ids  = [aws_security_group.lambda_sg.id]
  private_dns_enabled = true

  tags = {
    Name    = "${var.project_name}-logs-endpoint"
    Project = var.project_name
  }
}

########################################
# Security Group for Lambda
########################################
resource "aws_security_group" "lambda_sg" {
  name        = "${var.project_name}-lambda-sg"
  description = "Security group for snapshot cleanup Lambda function"
  vpc_id      = aws_vpc.main.id

  egress {
    description = "HTTPS to AWS endpoints"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name    = "${var.project_name}-lambda-sg"
    Project = var.project_name
  }
}

########################################
# IAM Role for Lambda
########################################
data "aws_iam_policy_document" "lambda_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda_role" {
  name               = "${var.project_name}-lambda-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json

  tags = {
    Project   = var.project_name
    ManagedBy = "Terraform"
  }
}

data "aws_iam_policy_document" "lambda_permissions" {
  # EC2 snapshot management
  statement {
    sid    = "EC2SnapshotAccess"
    effect = "Allow"
    actions = [
      "ec2:DescribeSnapshots",
      "ec2:DeleteSnapshot"
    ]
    resources = ["*"]
  }

  # CloudWatch Logs
  statement {
    sid    = "CloudWatchLogs"
    effect = "Allow"
    actions = [
      "logs:CreateLogGroup",
      "logs:CreateLogStream",
      "logs:PutLogEvents"
    ]
    resources = ["arn:aws:logs:*:*:*"]
  }

  # VPC networking (ENI management)
  statement {
    sid    = "VPCNetworking"
    effect = "Allow"
    actions = [
      "ec2:CreateNetworkInterface",
      "ec2:DescribeNetworkInterfaces",
      "ec2:DeleteNetworkInterface"
    ]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "lambda_policy" {
  name        = "${var.project_name}-lambda-policy"
  description = "Policy for EC2 snapshot cleanup Lambda"
  policy      = data.aws_iam_policy_document.lambda_permissions.json
}

resource "aws_iam_role_policy_attachment" "lambda_policy_attach" {
  role       = aws_iam_role.lambda_role.name
  policy_arn = aws_iam_policy.lambda_policy.arn
}

########################################
# Lambda Function
########################################
data "archive_file" "lambda_zip" {
  type        = "zip"
  source_file = "${path.module}/../lambda/snapshot_cleanup.py"
  output_path = "${path.module}/lambda_package.zip"
}

resource "aws_lambda_function" "snapshot_cleanup" {
  function_name    = "${var.project_name}-snapshot-cleanup"
  description      = "Deletes EC2 snapshots older than one year"
  role             = aws_iam_role.lambda_role.arn
  handler          = "snapshot_cleanup.lambda_handler"
  runtime          = "python3.12"
  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  timeout          = 900  # 15 minutes
  memory_size      = 256

  vpc_config {
    subnet_ids         = [aws_subnet.private.id]
    security_group_ids = [aws_security_group.lambda_sg.id]
  }

  environment {
    variables = {
      LOG_LEVEL = "INFO"
    }
  }

  depends_on = [
    aws_iam_role_policy_attachment.lambda_policy_attach,
    aws_cloudwatch_log_group.lambda_log_group
  ]

  tags = {
    Name    = "${var.project_name}-snapshot-cleanup"
    Project = var.project_name
  }
}

########################################
# CloudWatch Log Group
########################################
resource "aws_cloudwatch_log_group" "lambda_log_group" {
  name              = "/aws/lambda/${var.project_name}-snapshot-cleanup"
  retention_in_days = 30

  tags = {
    Project = var.project_name
  }
}

########################################
# EventBridge (CloudWatch Events) Rule
# Schedule: daily at 2:00 AM UTC
########################################
resource "aws_cloudwatch_event_rule" "daily_trigger" {
  name                = "${var.project_name}-daily-trigger"
  description         = "Triggers EC2 snapshot cleanup Lambda daily at 2:00 AM UTC"
  schedule_expression = "cron(0 2 * * ? *)"

  tags = {
    Project = var.project_name
  }
}

resource "aws_cloudwatch_event_target" "lambda_target" {
  rule = aws_cloudwatch_event_rule.daily_trigger.name
  arn  = aws_lambda_function.snapshot_cleanup.arn
}

resource "aws_lambda_permission" "allow_eventbridge" {
  statement_id  = "AllowEventBridgeInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.snapshot_cleanup.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.daily_trigger.arn
}

########################################
# CloudWatch Alarm – Lambda Errors
########################################
resource "aws_cloudwatch_metric_alarm" "lambda_errors" {
  alarm_name          = "${var.project_name}-lambda-errors"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "Errors"
  namespace           = "AWS/Lambda"
  period              = 86400  # 24 hours
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "Alarm if Lambda snapshot cleanup function errors occur"

  dimensions = {
    FunctionName = aws_lambda_function.snapshot_cleanup.function_name
  }

  tags = {
    Project = var.project_name
  }
}
