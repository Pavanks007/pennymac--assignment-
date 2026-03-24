import boto3
import logging
from datetime import datetime, timezone, timedelta

# Configure logging
logger = logging.getLogger()
logger.setLevel(logging.INFO)

# Age threshold for snapshot deletion (1 year)
SNAPSHOT_AGE_THRESHOLD_DAYS = 365

def lambda_handler(event, context):
    """
    AWS Lambda handler to delete EC2 snapshots older than one year.
    Author: Pavan Kumar S
    """
    ec2_client = boto3.client('ec2')
    cutoff_date = datetime.now(timezone.utc) - timedelta(days=SNAPSHOT_AGE_THRESHOLD_DAYS)

    logger.info(f"Starting snapshot cleanup. Deleting snapshots older than: {cutoff_date.strftime('%Y-%m-%d')}")

    deleted_count = 0
    failed_count = 0
    skipped_count = 0

    try:
        # Retrieve all snapshots owned by the current account
        paginator = ec2_client.get_paginator('describe_snapshots')
        page_iterator = paginator.paginate(OwnerIds=['self'])

        for page in page_iterator:
            snapshots = page.get('Snapshots', [])
            logger.info(f"Found {len(snapshots)} snapshots in this page.")

            for snapshot in snapshots:
                snapshot_id = snapshot['SnapshotId']
                start_time = snapshot['StartTime']
                description = snapshot.get('Description', 'No description')

                # Calculate snapshot age
                if start_time < cutoff_date:
                    logger.info(f"Deleting snapshot: {snapshot_id} | Age: {(datetime.now(timezone.utc) - start_time).days} days | Description: {description}")
                    try:
                        ec2_client.delete_snapshot(SnapshotId=snapshot_id)
                        logger.info(f"Successfully deleted snapshot: {snapshot_id}")
                        deleted_count += 1
                    except ec2_client.exceptions.ClientError as e:
                        error_code = e.response['Error']['Code']
                        error_message = e.response['Error']['Message']
                        if error_code == 'InvalidSnapshot.InUse':
                            logger.warning(f"Snapshot {snapshot_id} is in use and cannot be deleted: {error_message}")
                        else:
                            logger.error(f"Failed to delete snapshot {snapshot_id}: {error_code} - {error_message}")
                        failed_count += 1
                    except Exception as e:
                        logger.error(f"Unexpected error deleting snapshot {snapshot_id}: {str(e)}")
                        failed_count += 1
                else:
                    logger.debug(f"Skipping snapshot: {snapshot_id} (Age: {(datetime.now(timezone.utc) - start_time).days} days - within threshold)")
                    skipped_count += 1

    except Exception as e:
        logger.error(f"Error describing snapshots: {str(e)}")
        raise

    summary = {
        "deleted": deleted_count,
        "failed": failed_count,
        "skipped": skipped_count,
        "cutoff_date": cutoff_date.strftime('%Y-%m-%d')
    }

    logger.info(f"Snapshot cleanup complete. Summary: {summary}")
    return summary
