# BelieversMeet — Role and Permission Matrix

**Introspection date:** 15 December 2026  
**Target:** BelieversMeet-Staging (namosoubpvwbspuczzqj).  
**Important:** This catalogue contains global financial role definitions and permission mappings. It does not list individual users, assigned churches or real role assignments.

## 1. Platform role model

| Actor | Authority scope | Enforcement source | Key boundary |
|---|---|---|---|
| Guest / visitor | Public pages and allowed public operations | Public directory/views and server-side validation | No private church/member or finance access. |
| Member | Own profile and explicitly permitted community activity | Supabase Auth identity, profile, RLS, membership/relationship RPCs | A church join code is not a substitute for authenticated membership checks. |
| Church Admin | One approved church's administration | Active profile/church relationship plus server/database church-management checks | Does not inherit platform-wide Super Admin authority. |
| Pastor / Deacon / routed leader | Assigned church request/inbox work | Active appointed church leadership plus assigned request record | Public leadership-card visibility does not grant private request access. |
| Finance staff | Explicit financial tasks within one church | church_financial_user_roles plus permission keys and secure RPC checks | Finance role is distinct from Church Admin and is not platform-wide. |
| Platform Super Admin | Platform governance and oversight | private.platform_admins, is_platform_admin()/is_super_admin() and sensitive RPC checks | A profile role string or visible menu is not sufficient authority. |

The browser menu is presentation only. A hidden link or role badge is not an authorization control; database RLS/RPC and server validation decide access.

## 2. Financial role catalogue

The Staging database currently defines 6 active financial system roles. Each assignment is church-scoped through the separate user-role assignment table.

### Accountant (`accountant`)

Maintains accounting records, prepares journals, and performs authorized posting. Supplier-bill and expense workspaces are not part of the current Accounting release.

- Active: yes; system role: yes.
- Permission count: 24.

### Budget Manager (`budget_manager`)

Prepares and revises church and departmental budgets, maintains allocations, monitors budget performance, and submits budgets for review. Cannot approve their own submitted budgets or assign staff financial roles.

- Active: yes; system role: yes.
- Permission count: 10.

### Finance Administrator (`finance_administrator`)

Leads the church Accounting function and manages financial configuration and oversight, including the chart of accounts, funds, departments, accounting settings and periods. Does not assign or revoke financial staff roles; that authority belongs to the active Church Admin of the same approved church.

- Active: yes; system role: yes.
- Permission count: 45.

### Financial Approver (`financial_approver`)

Independently reviews and approves eligible submitted journals, budgets, bank and cash reconciliations, exchange rates, and foreign-exchange valuations within delegated controls. The reviewer must not be the original creator/preparer or submitter of the work being reviewed. This role also has permission to reopen eligible closed accounting periods with a mandatory reason and audit record; the user who closed a period cannot reopen it, and periods must be reopened in reverse chronological order. This role cannot assign or revoke financial staff roles.

- Active: yes; system role: yes.
- Permission count: 22.

### Financial Viewer (`financial_viewer`)

Read-only access to permitted accounting information, budgets, and financial reports. Cannot create, edit, approve, or post financial records and cannot assign staff roles.

- Active: yes; system role: yes.
- Permission count: 15.

### Treasurer (`treasurer`)

Oversees treasury activity, cash and bank reconciliation, and approves submitted budgets within delegated controls. Expense and supplier-bill approval workspaces are not part of the current Accounting release.

- Active: yes; system role: yes.
- Permission count: 23.

## 3. Permission-key matrix

A check mark means the live Staging global role-to-permission map contains that permission for the role. This is not a per-user assignment view.

| Permission key | Description | Accountant | Budget Manager | Finance Administrator | Financial Approver | Financial Viewer | Treasurer |
|---|---|---|---|---|---|---|---|
| `accounting.accounts.currency.manage` | Configure native currency and cash/bank/mobile-money classification for a ledger account. | — | — | ✓ | — | — | — |
| `accounting.accounts.manage` | Manage the chart of accounts. | ✓ | — | ✓ | — | — | — |
| `accounting.accounts.read` | View the chart of accounts. | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| `accounting.approvals.rules.manage` | Configure financial approval rules. | — | — | ✓ | — | — | — |
| `accounting.approvals.rules.read` | View financial approval rules. | — | — | ✓ | — | — | ✓ |
| `accounting.audit.read` | View financial audit history. | — | — | ✓ | — | — | ✓ |
| `accounting.bills.approve` | Approve eligible supplier bills. | — | — | ✓ | ✓ | — | ✓ |
| `accounting.bills.manage` | Create and manage supplier bills and bill payments. | ✓ | — | ✓ | — | — | — |
| `accounting.bills.read` | View supplier bills. | ✓ | — | ✓ | ✓ | ✓ | ✓ |
| `accounting.budgets.approve` | Approve eligible budgets. | — | — | ✓ | ✓ | — | ✓ |
| `accounting.budgets.manage` | Prepare and revise church budgets. | — | ✓ | ✓ | — | — | — |
| `accounting.budgets.read` | View church budgets. | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| `accounting.budgets.submit` | Submit budgets for approval. | — | ✓ | ✓ | — | — | — |
| `accounting.currencies.manage` | Enable and disable currencies for the church. | — | — | ✓ | — | — | — |
| `accounting.currencies.read` | View the ISO catalogue and church-enabled currencies. | ✓ | — | ✓ | ✓ | ✓ | ✓ |
| `accounting.departments.manage` | Manage financial departments. | — | — | ✓ | — | — | — |
| `accounting.departments.read` | View financial departments. | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| `accounting.exchange_rates.approve` | Independently approve exchange rates created by another user. | — | — | — | ✓ | — | — |
| `accounting.exchange_rates.manage` | Create and correct draft exchange rates. | — | — | ✓ | — | — | — |
| `accounting.exchange_rates.read` | View exchange rates and revision history. | ✓ | — | ✓ | ✓ | ✓ | ✓ |
| `accounting.expenses.approve` | Approve eligible expense requests. | — | — | ✓ | ✓ | — | ✓ |
| `accounting.expenses.create` | Create expense requests. | ✓ | — | ✓ | — | — | — |
| `accounting.expenses.read` | View expense requests and records. | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| `accounting.expenses.submit` | Submit expense requests for approval. | ✓ | — | ✓ | — | — | — |
| `accounting.fiscal_year.close` | Finalize an independently reviewed fiscal-year close. | — | — | ✓ | — | — | — |
| `accounting.fiscal_year.configure` | Configure the net-asset account mapping for an accounting fund. | — | — | ✓ | — | — | — |
| `accounting.fiscal_year.prepare` | Prepare a fiscal-year close and its draft closing journal. | ✓ | — | ✓ | — | — | — |
| `accounting.fiscal_year.read` | View fiscal-year closing runs, close lines and fund net-asset mappings. | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| `accounting.funds.manage` | Manage church funds and restriction metadata. | — | — | ✓ | — | — | — |
| `accounting.funds.read` | View church funds. | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| `accounting.fx_accounts.manage` | Configure fund-specific realized and unrealized foreign-exchange gain/loss accounts. | — | — | ✓ | — | — | — |
| `accounting.fx_valuation.approve` | Independently approve period-end foreign-exchange valuation runs. | — | — | — | ✓ | — | — |
| `accounting.fx_valuation.manage` | Prepare, calculate, submit and generate approved FX valuation journals. | ✓ | — | ✓ | — | — | ✓ |
| `accounting.fx_valuation.read` | View period-end foreign-exchange valuation runs and item details. | ✓ | — | ✓ | ✓ | ✓ | ✓ |
| `accounting.journals.approve` | Approve submitted accounting journals created by another user. | — | — | — | ✓ | — | — |
| `accounting.journals.create` | Create draft accounting journals. | ✓ | — | ✓ | — | — | — |
| `accounting.journals.post` | Post validated accounting journals. | ✓ | — | ✓ | — | — | — |
| `accounting.journals.read` | View accounting journals. | ✓ | — | ✓ | ✓ | ✓ | ✓ |
| `accounting.journals.reverse` | Create authorized journal reversals. | ✓ | — | ✓ | — | — | — |
| `accounting.periods.manage` | Create, close, and lock accounting periods. | — | — | ✓ | — | — | — |
| `accounting.periods.read` | View accounting periods. | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| `accounting.periods.reopen` | Reopen an eligible closed accounting period with an audited reason. | — | — | ✓ | ✓ | — | — |
| `accounting.reconciliation.approve` | Independently approve submitted bank and cash reconciliations. | — | — | — | ✓ | — | — |
| `accounting.reconciliation.manage` | Prepare and complete bank and cash reconciliations. | — | — | ✓ | — | — | ✓ |
| `accounting.reconciliation.read` | View bank and cash reconciliations. | ✓ | — | ✓ | ✓ | ✓ | ✓ |
| `accounting.reports.read` | View church financial reports. | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| `accounting.roles.read` | View financial role assignments. | — | — | ✓ | — | — | ✓ |
| `accounting.settings.manage` | Manage accounting settings. | — | — | ✓ | — | — | — |
| `accounting.settings.read` | View accounting settings. | ✓ | — | ✓ | — | ✓ | ✓ |

## 4. Separation-of-duties rules represented in role descriptions and workflows

- Budget Manager: prepares/revises and submits budgets; cannot approve their own submitted budget and cannot assign financial staff roles.
- Financial Approver: must differ from the original creator/preparer/submitter of the item being reviewed. This role includes constrained period reopening with a reason and audit record.
- Accountant: can create/post/reverse journals under its permission mapping, but the global map does not grant accounting.journals.approve.
- Finance Administrator: manages configuration/oversight, including accounts, funds, departments, periods, currencies, FX setup and settings. Its role description says it does not assign/revoke financial staff roles.
- Treasurer: has reconciliation management and submitted-budget approval permissions; FX valuation management is separately permissioned.
- Financial Viewer: the role description is read-only and its mapped permissions are read permissions.

## 5. Assignment authority and audit trail

- public.church_financial_roles is the global role catalogue.
- public.church_financial_role_permissions maps role IDs to permission keys.
- public.church_financial_user_roles stores church-scoped user assignments; client writes are prohibited and assignment/revocation must use secure RPCs.
- public.church_financial_role_audit records assignment/revocation history.
- The active Church Admin of the same approved church controls assignment/revocation of church finance staff roles. Finance Administrator and Financial Approver roles do not gain this authority merely from financial scope.

## 6. Authorization rules when building a screen or endpoint

1. Identify the signed-in user from the verified Supabase session.
2. Resolve the relevant church ID from trusted database state, not an arbitrary browser parameter.
3. Query effective permission keys for that user and church using the established helper/RPC.
4. Show controls only when the required permission is present.
5. Re-check the same permission inside the server/database mutation routine.
6. For approvals, verify the actor differs from preparer/submitter where required.
7. Record changes in the appropriate audit table/RPC.
8. Test allowed and denied cases with separate Staging accounts.

A permission mapping is not proof that a page or workflow is fully implemented. The global role descriptions note that supplier-bill and expense workspaces are not part of the current Accounting release, despite some keys existing in the catalogue.
