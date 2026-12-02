# Salesforce Data Archiving with Big Objects

A generic archive, delete and restore tool for Salesforce. It frees data storage by moving old records into a Big Object, keeps them searchable, and lets users bring them back when needed.

---

## Table of Contents

1. [Problem Statement](#1-problem-statement)
2. [Why This Solution](#2-why-this-solution)
3. [What Is a Big Object](#3-what-is-a-big-object)
4. [Solution Overview](#4-solution-overview)
5. [End-to-End Process](#5-end-to-end-process)
6. [Archived Related Records Component](#6-archived-related-records-component)
7. [Converting Records to JSON and Back](#7-converting-records-to-json-and-back)
8. [Components Created](#8-components-created)
9. [Data Model](#9-data-model)
10. [Security and Safety Controls](#10-security-and-safety-controls)
11. [Setup and Deployment](#11-setup-and-deployment)
12. [Testing](#12-testing)
13. [Limitations](#13-limitations)
14. [Before Production](#14-before-production)
15. [Glossary](#15-glossary)

---

## 1. Problem Statement

The production org's data storage is completely full, and old records that nobody uses day to day are the main cause.

**What is happening**

- Activity data (Tasks, Events) and other high-volume objects grow every day, and old records are never removed.
- When storage is full, the org risks failed saves, blocked data loads and integrations, and pressure to buy extra storage at a high cost.
- Deleting old data is not acceptable on its own, because the business may still need to see it or bring it back.

**What is needed**

- Free storage by moving old records out of normal Salesforce storage.
- Keep a safe copy first, so nothing is lost.
- Keep the moved data searchable and restorable.
- Let a business user do it from a simple screen: pick an object, pick a date range, see how much space will be freed, and confirm.
- Make the final delete step admin-approved and never automatic.
- Use one generic solution for many objects, not a separate build for each object.

---

## 2. Why This Solution

Big Objects store very large volumes of data outside normal data storage, while the data stays queryable inside Salesforce.

| Option | Result | Why it was or was not chosen |
| --- | --- | --- |
| Buy more storage | Works, but costly and the problem returns | Delays the problem, does not fix growth |
| Delete old data | Frees space fast | Data is lost for good, no view or restore |
| Export to files or an external system only | Frees space | Data leaves Salesforce, hard to search or restore, extra systems to maintain |
| **Big Object archive** | Frees space, data stays in Salesforce | **Chosen:** scalable, searchable by object and date, restorable |

**Why one generic Big Object**

- A Big Object cannot be changed easily after deploy, so one per object would multiply work and risk.
- Each record is stored as JSON text, so the same Big Object can hold Tasks, Events, Accounts or any other object.
- Adding an object to the tool is a configuration change (one custom metadata record), not new code.

**Why three separate stages**

- Backup, copy and delete are split on purpose. A problem in one stage stops the process before anything is lost.
- The delete stage runs only after an admin approves, and it deletes only records proven to exist in the archive.

---

## 3. What Is a Big Object

A Big Object is a Salesforce object built to hold hundreds of millions of rows, stored separately from normal data storage. Its API name ends with `__b`.

**Rules that shaped the design**

- **The index is fixed.** It is chosen at creation and cannot be changed after deployment.
- **Search follows the index.** Filters must follow the index order, for example Object Name first, then Created Date. Other filters, aggregates and OR conditions are not supported.
- **Insert only.** Rows are written with a special insert, saved immediately, with no rollback (even in tests). Rows cannot be edited or deleted the normal way.
- **Same index means overwrite.** Writing a row with the same index values replaces the old row, so duplicates cannot occur.
- **Limited features.** No triggers, flows, page layouts or normal reports.
- **No read after a save.** A Big Object cannot be queried after saving records in the same transaction. This shaped the restore and delete logic: each transaction does its Big Object read first, then its save.
- **Index text fields** total at most 100 characters, and index fields must be required.

---

## 4. Solution Overview

A custom tab called **Archive Manager** lets a user archive old records in three controlled stages, then view or restore them later. A second component, **Archived Related Records**, can be placed on any record page to find and restore archived children of that record.

```
ADMIN (once per archive run)
  Choose object -> Filters box (optional Created Dates + field filters) -> Calculate -> Confirm
     -> Stage 0: freeze matching IDs in Archive_Selection__b + compute UTC date bounds
     -> Stage 1: multi-part CSV backup
     -> Stage 2: copy to Big Object (JSON) + parent link rows
     -> Admin approves Delete
     -> Stage 3: delete only records verified in the archive (+ empty Recycle Bin)

ANY TIME
  Viewer tab:          search archive by object + date -> view JSON -> restore selected
  Archive Job page:    open any AJ-00XX record -> view/restore that job's archived records
  Restore this job:    restore a whole job in the background (with Legacy_Id__c parent remapping)
  Record page:         Archived Related Records -> search children of this record -> dry run & restore
```

**The Archive Manager tab has two parts**

- **Archive Data:** choose object, open the Filters section (optional Created Date From/To, searchable field-filter rows, filter logic, Add filter, Calculate), track progress, approve delete, restore a whole job, reset a stuck job, and click any Job Number in Recent Jobs (`AJ-00XX`).
- **View Archived Data:** search the archive cleanly by object and Created Date, inspect formatted JSON, and restore selected records (works past Page 11 / 2,000+ rows).

**Parent–Child & Restore Golden Rules**

- **Archive & Delete — Bottom-Up:** Archive and delete **child objects first, parent objects last** (e.g., `npe01__OppPayment__c` → `Opportunity` → `Contact` → `Account`) to avoid cascade-deleting unarchived children.
- **Restore — Top-Down:** Restore **parent objects first, child objects second** so `Legacy_Id__c` auto-remapping reconnects all parent lookups automatically.

---

## 5. End-to-End Process

### 5.1 Prepare: choose and estimate

1. The user opens the **Archive Data** tab and picks an object. The list comes from `Archivable_Object__mdt`, so only approved objects appear.
2. Inside the **Filters** section (shown once an object is picked):
   - **From / To (Created Date):** optional date bounds.
   - **Field filters:** click **Add filter** to add numbered rows (`#1`, `#2`...) with a single searchable label-only **Field** combobox (prioritizing `startsWith` matches, showing up to 30 with a count hint), **Operator**, and type-aware **Value** input (`picklist`, `boolean`, `date`, `datetime`, `number`, text).
   - Supports **All conditions match (AND)**, **Any condition matches (OR)**, and **Custom logic** such as `(1 OR 2) AND 3` or `1 AND NOT 2`.
   - Supports `Equals`, `Does not equal`, `Contains`, `Starts with`, `Greater than / Less than / At least / At most`, **`In` / `Not in`** (multi-select dual-listbox for picklists with comma-safe `List<String>` serialization, or comma-separated values for other fields), `Is blank`, and `Is not blank` (disabled on Checkbox/Boolean fields).
3. The user clicks **Calculate** (underneath **Add filter**). A clean **Archive review** confirmation popup shows Object, Created date range (only when entered), Filter criteria summary, Records to archive, and Estimated storage recovery.

**Logic**

- Date bounds use **UTC/GMT** (`Datetime.newInstanceGmt` and `endInclusive` up to `23:59:59.999 GMT`) consistently across selection, viewer, restore, and cleanup so admins in different timezones never miss midnight-boundary records.
- If dates are left blank, at least one field filter is required; `ArchiveSelectionBatch` automatically captures `minCreated.dateGmt()` and `maxCreated.dateGmt()` on the `Archive_Job__c` record so Viewer, Restore, and Cleanup continue to work with the Big Object index.
- Queries on `Task` and `Event` automatically include `AND IsDeleted = false ALL ROWS` so Salesforce-archived activities older than 365 days (`IsArchived = true`) are included.
- `ArchiveSelectionBatch` omits `ORDER BY` on selection queries to avoid Large Data Volume (LDV) sort timeouts.
- Field filters validate field names against `Schema.describe()`, bind typed values via `Database.*WithBinds()` in `AccessLevel.USER_MODE`, escape `%`/`_`/`\` `LIKE` wildcards, and reject repeated `NOT NOT` or custom logic that omits any defined filter condition.
- The size is an estimate of about 2 KB per record. 7,000 records show about 13.7 MB.

### 5.2 Stage 1: Backup to CSV files

When the user confirms, an `Archive_Job__c` record is created. The selection stage freezes matching record IDs in `Archive_Selection__b` and populates `From_Date__c` / `To_Date__c` if dates were omitted. Backup, archive, and delete all consume those frozen IDs; they do not rerun the filter.

**Checks before starting**

- Caller holds `Archive_Admin` object permissions (`requireArchiveAdmin()`).
- The object is on `Archivable_Object__mdt`, the user has delete permission, the object is not a binary-body blob object (`Attachment`, `Document`, `ContentVersion`), and it has a writable `Legacy_Id__c` External ID field so restored records can be recovered idempotently.
- No other job for the same object is in an active status.
- At least one record matches the criteria.

**What the backup does**

- Reads manifest-selected records (`batch size = 100`) and writes escaped CSV rows with header lines.
- Flushes mid-chunk inside the record loop whenever buffered text exceeds **750,000 characters** (`FLUSH_AT_CHARS`) to keep Apex heap well within the 12 MB async limit, attaching numbered `ContentVersion` CSV files to `Archive_Job__c` and re-emitting the header on each new part.
- Status moves from `Selecting` to `Backing Up` to `Backed Up`.

**Safety rule:** All batch classes check `AsyncApexJob.NumberOfErrors` and verify keyset cursor advancement in `finish()` to prevent silent partial runs or infinite re-chaining. If selection or backup encounters any error, the status becomes `Failed` (merging `Error_Log__c`), temporary manifest rows are cleaned up, and archiving never starts without a complete backup.

### 5.3 Stage 2: Copy to the Big Object

When the backup succeeds, Stage 2 starts automatically (`Status = Archiving`).

- Reads manifest-selected records, 100 at a time (`batch size = 100`, `MANIFEST_PAGE_SIZE = 5000` per page).
- Serializes accessible fields into JSON and stores them in `Archive_Record__b`. Records exceeding `ArchiveService.maxJsonLength()` (dynamically computed from `Archive_Record__b.Data__c` field length: `32,000` in existing sandboxes, or `131,000` when deployed at `131,072`) are skipped, counted as failed, and logged.
- Writes `Archive_Link__b` parent-lookup rows for every non-housekeeping lookup on the record, logging the first error detail if any link write fails.
- **Nothing is deleted in this stage.** The `Archive_Selection__b` manifest remains intact while in `Archived` status for Stage 3 Delete.

### 5.4 Stage 3: Delete from the source (admin approved)

After reviewing counts and backups, an admin clicks **Delete archived records from source** and confirms.

**Checks before starting:** Caller holds `Archive_Admin` permissions, `Archive_Job__c` is locked with `FOR UPDATE`, no other active batch is running for the object, caller holds delete permission on the object, `Status__c = 'Archived'`, and `Archived_Count__c > 0`.

**What the delete does**

1. Reads the job's frozen `Archive_Selection__b` manifest in 5,000-row pages (falling back to cursor-paging `Archive_Record__b` for legacy pre-manifest jobs).
2. Queries source records (`batch size = 50`, `2 SOQL` per chunk) and bulk-verifies them against `Archive_Record__b` via `readByCreatedDates()` (with `readOne()` fallback if a single second exceeds 2,000 rows).
3. Deletes only verified rows for this job (`Database.delete(toDelete, false)`).
4. Empties deleted IDs from the Recycle Bin wrapped in `try/catch` (non-fatal warning for objects without Recycle Bin support).
5. If **all** deletes fail (`deleted == 0 && notDeleted > 0`), preserves `Status__c = 'Archived'`, keeps `Archive_Selection__b` intact so the admin can fix the blocker and retry, and merges `Error_Log__c` with prior stage logs. Otherwise chains `ArchiveSelectionCleanupBatch` to delete manifest rows and marks the job `Deleted`.

### 5.5 Viewing archived data (Tab & `Archive_Job__c` Record Page)

- **View Archived Data tab (`archiveViewer`):** Search across the Big Object by **Object** + **From/To Created Date** with keyset cursor pagination (200 rows/page), **View JSON**, and key-based **Restore selected** (supports restoring rows on Page 11+ beyond 2,000 records, then auto-refreshes the page).
- **Archive Job record page (`Archive_Job_Record_Page.flexipage`):** Clicking any Job Number (`AJ-00XX`) in **Recent jobs** or the tracked Job card opens that `Archive_Job__c` record, where the embedded `archiveViewer` (`@api recordId`) automatically loads only that job's archived records (`searchArchiveByJob`), displays its applied filters, and supports **Refresh**, **Pagination**, **View JSON**, and **Restore selected**.

### 5.6 Restoring data

Restore brings archived records back via idempotent upsert on `Legacy_Id__c`.

**Option A: Restore a whole job**

1. Click **Restore this job** (valid from `Archived`, `Deleted`, or `Restored`), review accurate pending/unchanged counts, and confirm.
2. `startRestore` locks the job `FOR UPDATE`, checks `isCreateable()` and writable `Legacy_Id__c`, ensures no concurrent active batch, and runs `ArchiveRestoreBatch` (**batch size `50`** to stay safe under NPSP/FinDock/DLRS automation) using keyset cursor pagination (`read` / `readAfter`, no 10-year or 1,000/sec limit).
3. `Restored_Count__c` accumulates across re-runs. If every record in a restore fails, status reverts to its previous status (`Archived` or `Deleted`) instead of falsely marking `Restored`. When successful, any leftover `Archive_Selection__b` rows are cleaned up and status becomes `Restored`.

**Option B: Restore selected records** (from Viewer tab, `Archive_Job__c` record page, or `Archived Related Records` on parent record pages)

Every restore path runs a **dry run modal** first showing exact `restored`, `warnings`, `alreadyRestored`, `originalStillExists`, and `failed` counts before committing DML.

**How a record is rebuilt (`ArchiveRestoreService`)**

1. Broken JSON rows are counted as failed without stopping the rest of the batch.
2. Skips records whose original still exists (including `Task`/`Event` `ALL ROWS`) or that already exist by `Legacy_Id__c` (never creates duplicates).
3. Verifies all `REFERENCE` lookups AND ID-holding `STRING` fields (such as NPSP `npe01__Contact_Id_for_Role__c`, excluding `Legacy_Id__c`, `Name`, `Subject`, `Title`; plus `IsActive = true` checks on `User` and `RecordType`).
   - Unknown/uninstalled SObject key prefixes are handled safely without `NullPointerException`.
   - If a referenced parent was previously restored under a new ID (`Parent.Legacy_Id__c = oldParentId`), the lookup or text-ID field **automatically remaps to the new Parent ID**.
   - If a missing **optional** lookup cannot be resolved, it is cleared to `null` with a warning (prevents `INSUFFICIENT_ACCESS_ON_CROSS_REFERENCE_ENTITY`).
   - If a missing **required / Master-Detail** lookup cannot be resolved (`!isNillable()`), both dry run and restore report it as **failed** so the record stays safely in the Big Object until the parent is restored.
4. Skips known conflicting field combinations (`OpportunityLineItem.TotalPrice` when `UnitPrice` is present; `Account.Name` on Person Accounts) and converts writable fields back to native Apex types.
5. Upserts on `Legacy_Id__c` (`allOrNone = false`) and enqueues `ArchivePurgeJob` to remove restored `Archive_Link__b` and `Archive_Record__b` rows in a separate transaction.

### 5.7 Cleaning up restored records & stuck-job recovery

- **Cleanup (`ArchiveCleanupBatch`):** Uses keyset cursor pagination and multi-round dry-run sampling (`readJobSample` up to 5 rounds) to remove Big Object copies only when a restored copy with `Legacy_Id__c` exists and is older than N days (button hidden behind `SHOW_CLEANUP = false` in `archiveManager.js`).
- **Stuck-job recovery (`resetStuckJob`):** Tracked active jobs in `archiveManager` show a **Reset stuck job** button that queries `AsyncApexJob` to block resets if any batch is still queued/running, or safely resets stalled jobs back to `Archived`, `Deleted`, or `Failed` with a timestamped `MANUAL RESET` audit note in `Error_Log__c`.

---

## 6. Archived Related Records Component

A Lightning component for **record pages**. It shows archived (usually deleted) records related to the record being viewed, and lets the user search and restore them.

### Why a second Big Object

The main archive index (Object, Created Date, Record Id) cannot be searched by parent, and the index cannot be changed after deploy. So a second Big Object, **Archive Link**, is indexed by parent Id first.

### What is written at archive time

For every archived record, one Archive Link row is written per parent lookup, such as Task.WhatId and Task.WhoId. Owner, record type and similar housekeeping lookups are skipped. A link row is only written for a record that was actually archived. If a link write fails, the record is still archived and the job's error log says so.

### Example use case

**Green Hope Foundation** has about 500 Tasks from 2022. The admin archives and deletes all 2022 Tasks. A year later a fundraiser opens the Green Hope Account page, finds "Call about 2022 pledge" in the component, restores it, and the Task is back under the Account.

### What the user sees

| Control | Purpose |
| --- | --- |
| Object | Choose from child object types with archive links for this record |
| From / To (Created) | Filter by original created date |
| Table | Object, summary, created date, source record Id |
| Previous / Next | Browse 5 records per page through the Big Object index |
| Restore selected | Dry-run confirmation popup first (`dryRunRestore`), then restore (up to 50 at a time) |

**Only archived records are listed.** A row appears only if its record is really gone from Salesforce. There is no Status column.

- **Security:** `ArchiveRelatedController` enforces `UserRecordAccess` (`HasReadAccess` before reading/listing archived children and `HasEditAccess` before `restoreRelatedForParent`), and checks Big Object delete permissions before purging stale rows.
- The summary uses the first non-empty value among Subject, Name, Title and Description. For Opportunities it appends Close Date; for Recurring Donations it appends Date Established.
- Scans up to 25 index links per page (`SCAN_LIMIT`) and queries statuses once so active/restored children don't leave blank pages, using `readOne()` for restores even when >200 records share the same timestamp.
- If the original record still exists in Salesforce (archived but not deleted), the row is hidden but stays in the archive; if restored earlier, leftover archive/link rows are cleaned up.

### How it works

1. On load it reads Archive Link by the page record's Id (a fast index lookup) and lists only child object types linked to that record. The first available type is selected automatically.
2. Reads up to 5 rows per page using a keyset cursor on the Big Object index (Object Name, Created Date, Record Id); it does not use OFFSET.
3. Filters by the selected object and date.
4. Checks each row against the source object and Legacy Id. Rows whose record exists or was restored are not shown, and restored ones are removed from the archive.
5. On restore it first does all Big Object reads, then rebuilds the records through the same restore logic as the viewer. This respects the rule that no Big Object read can follow a save.
6. After a restore it refreshes the page's standard related lists.

### How to add it to a page

1. Open a record page (for example an Account), choose **Edit Page**.
2. Drag **Archived Related Records** onto the layout, save and activate.
3. Users need the **Archive Admin** permission set.

---

## 7. Converting Records to JSON and Back

**Record to JSON (archive)**

1. The query reads every field the user can read, skipping address, location and binary fields.
2. The record's filled fields become one JSON text of field and value pairs.
3. If the text exceeds 32,000 characters the record is not archived.
4. The JSON is stored in the Archive Record row. The index values (object name, created date, record Id) are stored as separate fields so the row can be searched.

Types in JSON: text, picklist and Ids are quoted text; dates and date/times are text in a fixed format; numbers stay numbers; true and false stay Boolean; empty fields are null.

**JSON to record (restore)**

JSON has no concept of date or lookup, so the tool reads the object's current field definitions and converts each value.

| Field in JSON | What the tool does |
| --- | --- |
| `attributes` (extra Salesforce info) | Ignored |
| Id, CreatedDate and other system fields | Ignored (cannot be written) |
| Empty values | Ignored |
| Formula and read-only fields | Ignored |
| Lookup fields | Checked first. Kept if the related record exists, otherwise cleared with a warning |
| Other writable fields | Converted to the right type and copied |

| Field type | JSON holds | Converted to |
| --- | --- | --- |
| Date | `"2024-01-12"` | Date |
| Date/Time | ISO text | Date/Time |
| Time | `"10:30:00.000Z"` | Time |
| Checkbox | true or false | Boolean |
| Number, Currency, Percent | number | Decimal |
| Text, picklist, email, phone | text | Text |

**What comes back different**

| Item | Original | Restored |
| --- | --- | --- |
| Id | Original Id | New Id (original kept in Legacy Id) |
| Created Date | Original date | Date of the restore |
| Owner (deleted or inactive user) | Original user | Empty, with a warning |
| Other field values | Original | Same |

---

## 8. Components Created

### 8.1 Data objects

| Component | Type | Purpose |
| --- | --- | --- |
| `Archive_Record__b` | Big Object | The generic archive. One row per archived record, full record as JSON |
| `Archive_Link__b` | Big Object | Finds archived records from their parent. One row per parent lookup |
| `Archive_Selection__b` | Big Object | Temporary job-to-record-ID manifest that freezes cohort membership until archiving completes |
| `Archive_Job__c` | Custom object | One record per archive run. Status, counts, estimate, saved filter criteria, error log, CSV backup files |
| `Archivable_Object__mdt` | Custom metadata | The approved list of objects. Adding an object is a configuration change |
| `Legacy_Id__c` | Text 18 field, External Id, Unique, on 271 of the 341 approved objects (Task and Event share it through the Activity object) | Stores the original Id on a restored record. Makes restore repeatable |

### 8.2 Apex classes

| Class | Role | What it does |
| --- | --- | --- |
| `ArchiveController` | Entry point | Receives every action from the Archive Manager screens, validates and starts the right process |
| `ArchiveRelatedController` | Entry point | Serves the Archived Related Records component: search by parent, dry run and restore |
| `ArchiveService` | Shared helper | Approved-object check, field list, parent lookup fields, summary, date handling, record count, size estimate, job and log updates |
| `ArchiveStore` | Big Object gateway | The only class that reads or writes the Big Objects. Replaced by a mock in tests |
| `ArchiveFilterService` | Filter validation | Describes filterable fields and builds bound SOQL filter clauses |
| `ArchiveSelectionBatch` | Selection | Applies the user filter once and writes the selected IDs to the manifest |
| `ArchiveBackupBatch` | Stage 1 | Creates CSV backup files from manifest IDs, then starts Stage 2 |
| `ArchiveBatch` | Stage 2 | Copies records into the Big Object as JSON and writes parent link rows |
| `ArchiveSelectionCleanupBatch` | Manifest cleanup | Removes temporary selection rows after archiving |
| `ArchiveDeleteBatch` | Stage 3 | Deletes only records verified in the archive, empties the Recycle Bin |
| `ArchiveRestoreService` | Restore logic | Rebuilds records from JSON with dry run, duplicate protection, `Legacy_Id__c` parent remapping, NPSP text-ID validation, and missing-ref checks |
| `ArchiveRestoreBatch` | Restore at scale | Keyset cursor-paged batch (`scope = 50`) that restores a whole job |
| `ArchivePurgeJob` | Restore clean-up | Queued after each restore. Removes the restored records' archive rows and parent link rows from the Big Object |
| `ArchiveCleanupService` | Cleanup logic | Decides which archive rows are safe to remove (restored copy exists and is old enough) and removes them with their link rows |
| `ArchiveCleanupBatch` | Cleanup at scale | Keyset cursor-paged batch that cleans up restored archive rows for a job |
| `ArchiveTest` | Tests | 53 automated unit tests covering dynamic filters, batch stages, parent remapping, guards, and controllers |

**How the classes connect**

```
ArchiveController
  startArchive -> ArchiveSelectionBatch -> ArchiveBackupBatch -> ArchiveBatch -> ArchiveStore
  startDelete  -> ArchiveDeleteBatch -> ArchiveSelectionCleanupBatch -> ArchiveStore
  startRestore -> ArchiveRestoreBatch -> ArchiveRestoreService -> ArchivePurgeJob -> ArchiveSelectionCleanupBatch
  startCleanup -> ArchiveCleanupBatch -> ArchiveCleanupService -> ArchiveStore (read, deleteLinks, deleteRows)
  search / searchArchiveByJob / dryRunSelectedKeys / restoreSelectedKeys -> ArchiveStore, ArchiveRestoreService

ArchiveRelatedController
  searchRelated -> ArchiveStore (readLinksAfter) + UserRecordAccess
  restoreRelatedForParent -> ArchiveStore (readOne) -> ArchiveRestoreService -> ArchivePurgeJob

All classes use ArchiveService for shared rules.
```

### 8.3 Screens and access

| Component | Purpose |
| --- | --- |
| `archiveHome` | Container with two tabs: Archive Data and View Archived Data |
| `archiveManager` | Main screen: Object picker, Filters section (Created Dates + dynamic field filters + Add filter + Calculate), job card with clickable Job link and stuck-job reset, Recent Jobs (up to 200) |
| `archiveViewer` | Dual-mode viewer: Object + Date search on View Archived Data tab, and `@api recordId` job-specific viewer on `Archive_Job_Record_Page` |
| `archivedRelatedList` | Record page component: archived related records, dry-run confirmation modal, and restore |
| Archive Manager tab, app & flexipages | Custom tab, Lightning app, `Archive_Manager` AppPage, and `Archive_Job_Record_Page` RecordPage |
| `Archive_Admin` permission set | Access to the app, all 15 production classes (including `ArchivePurgeJob`), Big Objects, editable `Archive_Job__c.Filter_JSON__c`, and `Legacy_Id__c` fields |

### 8.4 Approved objects

The Archivable Object list holds **341 objects**: standard and custom data objects. Setup, security and system objects are excluded on purpose (for example PermissionSet, ObjectPermissions, Group, Oauth objects, Localization objects, Data Cloud, Devops and Calculation objects, and the tool's own `Archive_Job__c`). To add or remove an object, add or delete a record of the custom metadata type. Restore additionally needs the Legacy Id field on that object.

**Legacy Id coverage.** The Legacy Id field exists on **271 of the 341** approved objects, including Account, Contact, Case, Opportunity, Lead, Campaign Member and all custom and managed-package objects. It is in the Archive Admin permission set for all of them.

**70 objects cannot have it.** Salesforce does not allow custom fields on them, so they can be archived and deleted but **cannot be restored**. Consider removing them from the approved list. They are:

- Content and files: Attachment, ContentAsset, ContentDistribution, ContentFolder, ContentNote, ContentTaxonomy, ContentTaxonomyRelatedTerm, ContentTaxonomyTerm, ContentTaxonomyTermRelatedTerm, Document, Note, EnhancedLetterhead
- Feed and groups: FeedItem, FeedComment, IdeaComment, CollaborationGroup, CollaborationGroupMember, CollaborationGroupMemberRequest, CollaborationGroupRecord, CollaborationInvitation, Topic, TopicAssignment, Vote
- Case and email: CaseComment, CaseContactRole, CaseSolution, CaseTeamMember, CaseTeamTemplate, CaseTeamTemplateMember, CaseTeamTemplateRecord, EmailMessageRelation, EmailTemplate, EventRelation, ListEmail, ListEmailIndividualRecipient, ListEmailRecipientSource, ListEmailSentResult, MacroInstruction
- Roles and partners: AccountContactRole, AccountPartner, ContractContactRole, OpportunityCompetitor, OpportunityContactRole, OpportunityPartner, Partner
- Action plans and lists: ActionPlanItem, ActionPlanItemDependency, ActionPlanTemplate, ActionPlanTemplateItem, ActionPlanTemplateItemValue, ActionPlanTemplateVersion, ActionPlnTmplItmDependency, ActionableList, ActionableListAssignment, ActionableListDefFltrCond, ActionableListDefFltrCrit, ActionableListDtastClmnUsr, ActionableListFilterCondition, ActionableListFilterCriteria
- Other: ActivationTrgtIntOrgAccess, CalendarView, CategoryData, ConferenceNumber, Holiday, LiveChatTranscriptEvent, PaymentGatewayLog, ProductSellingModelOption, RecommendationResponse, SearchPromotionRule, TodayGoal

---

## 9. Data Model

### 9.1 Archive Record (Big Object)

| Field | Index | Purpose |
| --- | --- | --- |
| Object Name (text 60) | 1 | Which object the record came from |
| Created Date (date/time) | 2 | The original created date, for date range searches |
| Record Id (text 18) | 3 | The original Id. Together the index fields make each row unique |
| Data (long text 32,000) | | The whole record as JSON |
| Job Id (text 18) | | The Archive Job that created the row |
| Archived On (date/time) | | When the row was archived |

### 9.2 Archive Link (Big Object)

| Field | Index | Purpose |
| --- | --- | --- |
| Parent Record Id (text 18) | 1 | The parent record the child points to |
| Child Object Name (text 60) | 2 | Which object the archived child is |
| Created Date (date/time) | 3 | The child's original created date |
| Record Id (text 18) | 4 | The child's original Id |
| Summary (text 255) | | Short label shown in the list |
| Job Id (text 18) | | The Archive Job that created the row |

### 9.3 Archive Selection (Big Object)

Temporary manifest indexed by Archive Job Id, then Source Record Id.

| Field | Index | Purpose |
| --- | --- | --- |
| Archive Job Id (text 18) | 1 | The job that selected the record |
| Source Record Id (text 18) | 2 | The frozen member of the job's cohort |

Rows are removed after the archive stage; the durable cohort is represented by that job's Archive Record rows.

### 9.4 Archive Job (custom object)

Auto-number name `AJ-0001`. Fields: Object Name, From Date, To Date, Filter Criteria, Record Count, Estimated MB, Status, Backed Up Count, Archived Count, Deleted Count, Failed Count, Restored Count, Restore Failed Count, Archive Rows Removed, Error Log.

**Statuses:** Pending, Selecting, Backing Up, Backed Up, Archiving, Cleaning Manifest, Archived, Deleting, Deleted, Restoring, Restored, Cleaning Up, Failed.

---

## 10. Security and Safety Controls

| Control | Where | What it prevents |
| --- | --- | --- |
| Admin CRUD, `FOR UPDATE` locks & `UserRecordAccess` | Controllers | Enforces `Archive_Admin` permissions, row locks on job transitions, parent `HasReadAccess`/`HasEditAccess`, and blocks concurrent batches |
| Unsafe / unrestorable object guard | `startArchive` | Blocks blob objects (`Attachment`, `Document`, `ContentVersion`) and objects lacking writable `Legacy_Id__c` |
| Batch error & cursor-progress guards | All 6 batch classes | Checks `AsyncApexJob.NumberOfErrors` and ensures cursor advancement so partial runs never look clean or loop infinitely |
| Stuck-job recovery guard | `resetStuckJob` | Checks `AsyncApexJob` before resetting a stalled job so active batches are never overridden |
| Approved object list | Every action | Archiving an object nobody approved |
| Filter field describe and bound values | Selection | Unsupported fields and filter-value query injection |
| Delete permission check | Start of archive | A user archiving an object they could not delete themselves |
| One running job per object | Start of archive | Double clicks and two jobs clashing on the same data |
| Backup must succeed | Stage 1 | Archiving or deleting without a readable backup |
| Per-row result on archive | Stage 2 | Counting a record as safe when it was not saved |
| Admin approval | Stage 3 | Automatic or accidental deletion |
| Verify in archive before delete | Stage 3 | Deleting a record that is not in the Big Object |
| Partial success on delete | Stage 3 | One blocked record stopping the rest |
| Status checks | Delete and restore | Deleting before the archive finished, or restoring from an invalid job |
| Dry run first | Restore | Surprises. The user sees the outcome before anything is created |
| Skip existing and already restored | Restore | Duplicate records |
| Clear missing related records | Restore | One deleted parent failing the whole record |
| Limits on selection and date range | Restore | Salesforce limits being exceeded |
| Class access by permission set | All Apex | Users without the Archive Admin permission set using the tool |

---

## 11. Setup and Deployment

The project is in metadata (mdapi) format, deployed to the ALM UK sandbox.

**Folder contents**

- `classes/` the 16 Apex classes (15 production + `ArchiveTest`)
- `lwc/` the 4 Lightning components
- `objects/` Archive Record, Archive Link, Archive Selection, Archive Job, Archivable Object and the Activity field
- `customMetadata/` the approved object records
- `flexipages/`, `tabs/`, `applications/` the Archive Manager app page, Archive Job record page (`Archive_Job_Record_Page`), tab and app
- `permissionsets/` Archive Admin
- `package.xml` the manifest

**Deploy steps**

1. Deploy the folder with the Salesforce CLI as a metadata directory deploy.
2. Assign the **Archive Admin** permission set to the users who run the tool.
3. Open the **Archive Manager** app.
4. To use the record page component, add **Archived Related Records** to a record page in the Lightning App Builder.

**Notes**

- A deploy that runs only the specified tests can fail the coverage check on classes that are not part of the test run. Run the full test class separately.
- Big Object indexes cannot be changed after deploy. Changes to the index mean a new Big Object.
- The Big Object writes in tests are real, so tests use a mock store and never write to the real Big Objects.

**Adding a new object to the tool**

1. Add a Custom Metadata record of type Archivable Object with the object's API name.
2. To make restore work, add the **Legacy Id** field (Text 18, External Id, Unique) to that object and give the permission set access to it. In a metadata deploy, list the field as a `CustomField` member in `package.xml` (for custom objects, listing the whole object would require its label).

---

## 12. Testing

- **Unit tests:** **53 automated unit tests** in `ArchiveTest`, all passing with **≥ 75% coverage across every production class**. Covers dynamic field filtering (`AND`, `OR`, `IN`/`NOT IN`, comma-safe `List<String>`, custom logic, `COMBOBOX`, wildcard escaping, negative validations), UTC date bounds, `Task`/`Event` `ALL ROWS`, manifest-frozen Selection → Backup (mid-chunk CSV flush) → Archive → Verified Delete (including failed-delete preservation), Restore (whole job, key-based Viewer selection, parent `archivedRelatedList` access & pagination, `Legacy_Id__c` parent remapping, NPSP text-ID validation, Master-Detail vs optional lookups, idempotency, cumulative counts), Cleanup, Cascade-delete child discovery, Stuck-job reset, and `ArchiveStore`.
- **Coverage:** ArchiveStore 80%, ArchiveRestoreBatch 80%, ArchiveCleanupBatch 80%, ArchiveCleanupService 85%, ArchiveRestoreService 88%, ArchiveBackupBatch 86%, ArchiveService 91%, ArchiveController 92%, ArchiveDeleteBatch 94%, ArchiveBatch 95%, ArchiveRelatedController 96%. All above the 75% production requirement.
- **Test limitation:** deleting or inserting a Big Object row that does not exist, from a unit test, crashes with an uncatchable platform error, so the real Big Object write and delete are only covered with empty lists in unit tests. They are verified in the end-to-end run below.
- **End-to-end in the sandbox, with real Big Objects**
  - Archive, delete and restore of test Tasks, including a whole-job restore and a repeat restore that created no duplicates.
  - Parent link rows written for a test Account's Tasks, search by parent with the object and date filters, dry run, restore, and the status changing to Restored.
  - Cleanup on real data: the dry run correctly kept restored copies that were too recent, and the real delete removed the archive rows and their parent link rows for the restored test Tasks, with 0 failures. The restored Tasks in Salesforce were untouched and the Related Records tab then showed no rows for that Account.

---

## 13. Limitations

### 13.1 Big Object limits

- **The index cannot change.** A different search path needs a new Big Object and a data move.
- **Search is only by Object and Created Date** in the viewer, and by Parent in the record page component. Values inside the JSON cannot be filtered.
- **Field filters freeze cohort membership only.** If source values change after selection, the backup/archive capture the values present when those stages read the records.
- **No reports, flows or list views** on archived data.
- **Rows cannot be edited or deleted** the normal way.

### 13.2 Row and size limits

| Area | Limit | Reason |
| --- | --- | --- |
| Viewer search | 200 rows per page (keyset cursor) | Browse all matching archived rows without loading everything at once |
| Restore selected (viewer) | 200 records (`readByCreatedDates` + `readOne`) | Works across all pages including Page 11+ (> 2,000 rows) within Salesforce save limits |
| Record page component | 5 shown per page (scans up to 25 links), 50 selected | Skips existing/restored rows cleanly and restores via `readOne()` |
| Restore & cleanup of a whole job | 1,000 rows read per keyset page, batch size 50 (restore) | Cursor pagination handles any date span or per-second volume while protecting trigger/CPU limits |
| One record in the archive | Dynamic `ArchiveService.maxJsonLength()` (`32,000` or `131,000` chars) | Set `Archive_Record__b.Data__c` to `131072` before first deploy to allow up to 131 KB JSON |
| Delete verification | Manifest-driven, 50 source rows per chunk (2 SOQL queries) | Bulk-verifies against `Archive_Record__b` (`readByCreatedDates`) before deleting |

### 13.3 Restore behaviour

- Restored records are **new records** with a new Id and a new Created Date. The original Id is kept in Legacy Id.
- **Triggers, flows and automation run** on restored records (and parent deletes cascade-delete Master-Detail children).
- **Parent–child auto-remapping:** When both Parent and Child were archived and deleted, restoring the **Parent first** and the **Child second** automatically remaps the Child's parent lookups and NPSP ID-holding text fields via `Legacy_Id__c`.
- **Missing related records:** Optional lookups and deleted ID text fields are cleared with a warning; required / Master-Detail lookups fail cleanly in both dry run and restore so the child stays safely in the Big Object.
- **Idempotent & cumulative:** Re-running Restore skips already-restored rows (`Legacy_Id__c`) and originals, accumulates `Restored_Count__c`, and reverts job status if every record fails.

### 13.4 Object scope

- Deleting a parent record cascade-deletes its Master-Detail children and runs triggers (for example, NPSP Recurring Donations regenerating `Pledged` Opportunities). Always archive/delete **Bottom-Up** (children first) and restore **Top-Down** (parents first).

### 13.5 Archived Related Records component

- **Only records archived after the component was added have link rows.** Earlier archives can be found on the View Archived Data tab or `Archive_Job__c` record page.
- Respects `UserRecordAccess` (`HasReadAccess` to view, `HasEditAccess` to restore) and shows a dry-run confirmation modal before restoring.

### 13.6 Other

- The size is an estimate (about 2 KB per record).
- CSV backups use file storage. They are small but not free, and old ones should be reviewed.
- The Recycle Bin purge is permanent. After Stage 3 the only copies are the Big Object and the CSV backup.

---

## 14. Before Production

- [ ] Trim `Archivable_Object__mdt` to only approved business data objects (remove org config objects like `npsp__Trigger_Handler__c`, `dlrs__LookupRollupSummary__c`, `EmailTemplate`, and the 70 non-restorable objects listed in section 8.4).
- [ ] Set `Archive_Record__b.Data__c` length to `131072` **before first Production deployment** so wide records up to 131 KB archive cleanly.
- [ ] Deploying 269 new custom fields to production touches many objects, including managed-package ones. Plan a deployment window and test in a full sandbox first.
- [ ] Choose the first objects to archive. Start with objects that have no child records, such as Task, Event and log-type custom objects.
- [ ] Run a trial archive on a small date range. Check the CSV backup, check the rows in the viewer, run delete and confirm the storage drop.
- [ ] Test a restore on the trial data, including a record whose related record no longer exists.
- [ ] Test the record page component on a page with archived children.
- [ ] Decide who receives the Archive Admin permission set and who may approve the delete step.
- [ ] Decide how long CSV backup files are kept and who removes them.
- [ ] Confirm that triggers and flows on the target objects behave correctly when restored records are created.
- [ ] Review the 341-object list and remove any object that should never be archived in your org.
- [ ] Optional: a backfill job for parent links of earlier archives, a separate job record for every restore, a list view or report on Archive Job.

---

## 15. Glossary

| Term | Meaning |
| --- | --- |
| Big Object | A Salesforce object for very large data volumes, stored outside normal data storage (`__b`) |
| Index | The fixed set of fields a Big Object is stored and searched by |
| Archive Job | One record per archive run that tracks status, counts and the error log |
| Dry run | A restore simulation that shows the result without saving anything |
| Legacy Id | A field on restored records holding the original record Id |
| Upsert | Create the record if it does not exist, otherwise update it |
| Batch | A background process that handles large data in small groups |
| Allow-list | The list of objects the tool is permitted to archive |
| Archive Link | A Big Object row that points an archived record to its parent |
