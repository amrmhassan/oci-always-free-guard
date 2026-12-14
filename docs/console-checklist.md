# OCI Console checklist

Read first, change only with the owner's approval.

## Read

1. **Account type**: Billing & Cost Management > Upgrade and Manage Payment.
   Free Tier (Always Free) or Pay As You Go.
2. **Instances** (every compartment): shape, OCPU, memory, "Always Free" label.
3. **Metrics** for the VM: Observability > Monitoring > Metrics Explorer,
   namespace `oci_computeagent`, last 7 days:
   1. `CpuUtilization[1h].percentile(0.95)`
   2. `MemoryUtilization[1h].mean()` and `.min()`
   3. `NetworksBytesIn[1h].rate()` and `NetworksBytesOut[1h].rate()`
   If `MemoryUtilization` has no data, the Cloud Agent or its monitoring
   plugin is off (Instance > Oracle Cloud Agent tab).
4. **Storage**: Block Storage > Boot Volumes and Block Volumes, total vs
   200 GB; volume backups vs 5.
5. **Money**: Cost Analysis (last months), Budgets, Quotas (Governance >
   Quota Policies).
6. **Notices**: the bell icon and Announcements, plus the account email.
7. **Identity**: your user > Security: MFA enabled, bypass codes generated,
   recovery email set.

## Set (owner approves each)

1. Upgrade to Pay As You Go (needs a card; Always Free stays free).
2. Budget: target the root compartment, small monthly amount, alert at
   100% actual and 100% forecast to your email.
3. Optional quota policy that blocks paid shapes, for example
   `zero compute-core quotas in tenancy` then allow only the A1 family you use.
   Test with care: a wrong quota can block legitimate work.
4. MFA bypass codes, saved offline.
5. Sign in at least once a month.
