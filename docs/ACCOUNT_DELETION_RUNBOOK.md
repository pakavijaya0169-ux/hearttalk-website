# HeartTalk Account Deletion — Support Runbook

Status: **Manual process; not automated**  
Last reviewed: 2026-12-05

## User-facing request channels

- In app: Profile → Profile settings → Request account deletion.
- External web resource: https://pakavijaya0169-ux.github.io/hearttalk-website/delete-account.html
- Support mailbox: hearttalk.support@gmail.com

The request email includes the signed-in HeartTalk user ID and the registered email/phone where available. External requests ask for a username and registered contact. Never ask the user for a password, OTP, UPI PIN, or card security code.

## Before processing

1. Verify that the requester controls the account using the registered contact channel or an authenticated in-app request. Do not delete an account solely because an unverified third party supplied a username or phone number.
2. Identify the target user UUID and confirm the account to be deleted with the requester.
3. Check for active calls, unresolved disputes, uncredited payments, pending refunds, pending Host withdrawals, unpaid balances, and any open safety investigation. Resolve or document these before processing.
4. Review host_kyc_documents, host_video_proofs, host_payout_requests, hearttalk_host_payout_requests, hearttalk_host_cash_ledger, hearttalk_call_session_earnings, payment order/transaction records, and admin-audit records. Retain only the minimum records that have a documented legal, regulatory, security, fraud-prevention, or financial-record basis.

## Important database constraint

The production schema contains ON DELETE RESTRICT / NO ACTION foreign keys from financial, payout, earnings, identity and admin-audit tables to auth.users. Several of those user-reference columns are non-nullable. A direct auth.admin.deleteUser() can therefore fail, or a hurried attempt to work around the failure can damage accounting and audit trails.

**Do not run a blind hard delete and do not delete financial rows simply to make the Auth delete succeed.** A controlled migration is needed to support nulling or pseudonymising retained foreign-key references while preserving financial amounts, order references, payout status and audit history. That migration must be reviewed before an automated deletion function is deployed.

## Personal data and storage review

After the approved retention decision and migration exist:

1. Delete or de-identify the user's profile and personal identifiers.
2. Remove personal user-generated content that should not remain visible to other users, including profile media, chat media, forum uploads, and other user-owned files.
3. Inspect the private host-verification and host-video-proofs buckets and the host_kyc_documents references. Delete verification media when its stated 90-day pending / 30-day post-decision retention period has elapsed, unless a documented legal hold applies.
4. Keep only legally required financial, fraud-prevention, safety or audit information. Remove direct identifiers or pseudonymise them where legally appropriate and technically safe.
5. Delete the Auth account only after every blocking foreign key has been handled by the approved migration and storage cleanup has succeeded.

## Completion verification

- Confirm the Auth user can no longer sign in.
- Confirm the profile and personal content are no longer accessible.
- Confirm user-owned storage objects are removed where required.
- Confirm no unnecessary personal identifiers remain in retained payment, payout, earnings, report or audit rows.
- Record completion date, the support request reference, and the categories of data retained with the legal basis. Do not record passwords, OTPs, private keys, or full identity documents in the support notes.

## Current limitation

The in-app and external request-entry paths are published, but there is not yet an automated deletion executor or a complete anonymisation migration. Do not tell users that their data has been deleted until the support process has actually completed and the checks above have passed.
