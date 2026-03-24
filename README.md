# EC2 Snapshot Cleanup — Lambda Automation
**Author:** Pavan Kumar S

Automated AWS Lambda solution to **delete EC2 snapshots older than one year**, deployed inside a private VPC and triggered daily via Amazon EventBridge.

---

## Architecture Diagram

![EC2 Snapshot Cleanup Architecture](architecture-diagram.svg)

---

## Project Structure

```
lambda-snapshot-cleanup/
├── lambda/
│   └── snapshot_cleanup.py      # Lambda handler (Python 3.12)
├── terraform/
│   ├── main.tf                  # All AWS infrastructure
│   ├── variables.tf             # Input variables
│   ├── outputs.tf               # Output values
│   └── terraform.tfvars         # Variable overrides
├── architecture-diagram.svg     # Infrastructure diagram
└── README.md                    # This file
```

---

## IaC Tool — Terraform

**Why Terraform?**
- **State management** — tracks real infrastructure vs desired config; detects drift
- **Plan / Apply workflow** — review all changes with `terraform plan` before applying
- **Reusability** — variables make it easy to replicate across environments
- **Inline packaging** — `archive_file` bundles Lambda code automatically; no shell scripts needed
- **Ecosystem** — largest provider registry of any IaC tool

---

## Infrastructure Components

| Resource | Value | Purpose |
|----------|-------|---------|
| VPC | `10.0.0.0/16` | Isolated network for Lambda |
| Private Subnet | `10.0.1.0/24` (us-east-1a) | Lambda runs here — no public IP |
| VPC Endpoint — EC2 | Interface type | Lambda calls EC2 API without NAT |
| VPC Endpoint — Logs | Interface type | Lambda writes CloudWatch Logs without NAT |
| Security Group | Egress 443 only | Restricts Lambda to HTTPS traffic only |
| IAM Role | Least privilege | Only describe/delete snapshot + VPC ENI + logs |
| Lambda | Python 3.12, 15 min | Snapshot cleanup function |
| EventBridge Rule | `cron(0 2 * * ? *)` | Triggers Lambda daily at 02:00 UTC |
| CloudWatch Log Group | 30-day retention | Stores all Lambda execution logs |
| CloudWatch Alarm | Errors > 0 | Alerts on any Lambda failure |

---

## Prerequisites

| Tool | Version |
|------|---------|
| Terraform | >= 1.3.0 |
| AWS CLI | >= 2.x |

Configure AWS credentials before deploying:

```bash
aws configure
```

---

## Step 1 — Deploy Infrastructure

```bash
cd terraform/

terraform init      # Download providers
terraform plan      # Preview what will be created
terraform apply     # Create all resources
```

Terraform automatically packages `snapshot_cleanup.py` into a ZIP and deploys the Lambda — no separate step needed.

---

## Step 2 — Update Lambda Code

After modifying `snapshot_cleanup.py`, redeploy with either:

```bash
# Option A — Terraform (recommended)
terraform apply

# Option B — AWS CLI
cd lambda/
zip lambda_package.zip snapshot_cleanup.py
aws lambda update-function-code \
  --function-name ec2-snapshot-cleanup-snapshot-cleanup \
  --zip-file fileb://lambda_package.zip
```

---

## Step 3 — Invoke Manually

```bash
aws lambda invoke \
  --function-name ec2-snapshot-cleanup-snapshot-cleanup \
  --log-type Tail \
  --payload '{}' \
  output.json

cat output.json
```

---

## VPC Configuration

The Lambda function is attached to the VPC via `vpc_config` in `main.tf`:

```hcl
vpc_config {
  subnet_ids         = [aws_subnet.private.id]
  security_group_ids = [aws_security_group.lambda_sg.id]
}
```

To override defaults, edit `terraform/terraform.tfvars`:

```hcl
aws_region          = "us-east-1"
project_name        = "ec2-snapshot-cleanup"
vpc_cidr            = "10.0.0.0/16"
private_subnet_cidr = "10.0.1.0/24"
```

---

## Assumptions

| Assumption | Detail |
|------------|--------|
| AWS Region | `us-east-1` (configurable via `var.aws_region`) |
| Snapshot ownership | Only snapshots owned by the current account (`OwnerIds: ['self']`) |
| Age threshold | 365 days calculated from snapshot `StartTime` |
| Schedule | Daily at 02:00 UTC |
| No NAT Gateway | VPC Interface Endpoints used — avoids ~$32/month NAT cost |
| Single AZ | Private subnet in AZ `a`; add more `aws_subnet` blocks for multi-AZ |
| No pip dependencies | Lambda uses only `boto3` — pre-installed in the AWS Python runtime |

---

## Monitoring

### CloudWatch Logs

All executions write to:
```
/aws/lambda/ec2-snapshot-cleanup-snapshot-cleanup
```

**Useful CloudWatch Insights queries:**

```
# All deletions
fields @timestamp, @message
| filter @message like /Deleting snapshot/
| sort @timestamp desc

# All failures
fields @timestamp, @message
| filter @message like /Failed/ or @message like /Error/

# Daily summary
fields @timestamp, @message
| filter @message like /cleanup complete/
```

### Key Metrics (AWS/Lambda namespace)

| Metric | Purpose |
|--------|---------|
| `Errors` | Execution failures — alarm fires at threshold > 0 |
| `Duration` | Execution time |
| `Invocations` | Confirms EventBridge is triggering daily |
| `Throttles` | Concurrency limit hits |

---

## Teardown

```bash
cd terraform/
terraform destroy
```

---

## Security Notes

- IAM follows **least privilege** — only `DescribeSnapshots` and `DeleteSnapshot` are granted
- Lambda has **no inbound rules** — fully private, no public IP
- Egress restricted to **HTTPS (443) only**
- VPC Interface Endpoints ensure all AWS API traffic **never leaves the AWS network**
- No credentials embedded — Lambda authenticates via the attached IAM role
