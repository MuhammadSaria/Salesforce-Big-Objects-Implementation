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
  Choose object + dates -> Calculate -> Confirm
     -> Stage 1: CSV backup
     -> Stage 2: copy to Big Object (JSON) + parent link rows
     -> Admin approves Delete
     -> Stage 3: delete only records verified in the archive

ANY TIME
  Viewer tab:        search archive by object + date -> view JSON -> restore selected
  Restore this job:  restore a whole job in the background
  Record page:       Archived Related Records -> search children of this record -> restore
```

**The Archive Manager tab has two parts**

- **Archive Data:** choose object and dates, calculate, archive, track progress, approve delete, restore a whole job, recent jobs.
- **View Archived Data:** search the archive by object and date, read any record as JSON, restore selected records.

---

## 5. End-to-End Process

### 5.1 Prepare: choose and estimate

1. The user opens the Archive Manager tab and picks an object. The list comes from the Archivable Object custom metadata, so only approved objects appear.
2. The user enters a From and To date.
3. The user clicks **Calculate**. A popup shows the record count and the approximate storage to be freed.

**Logic**

- The date range filters on the record's Created Date, from the start of the From day up to the end of the To day, in the user's time zone. A record created late on the To day is included.
- The size is an estimate of about 2 KB per record. 7,000 records show about 13.7 MB.

### 5.2 Stage 1: Backup to CSV files

When the user confirms, an Archive Job record is created and the backup starts.

**Checks before starting**

- The object is on the approved list.
- The user has delete permission on the object.
- No other job for the same object is still running.
- At least one record matches the date range.

**What the backup does**

- Reads matching records in groups of 200 and writes them as CSV rows, with a header line of field names.
- Escapes values with commas, quotes or line breaks, so the CSV opens correctly in Excel.
- When the text reaches about 1.5 million characters, it is saved as a File attached to the Archive Job and a new part starts.
- Status moves from Backing Up to Backed Up.

**Safety rule:** if the backup has any error, the status becomes Failed and the process stops. The archive never continues without a good backup.

### 5.3 Stage 2: Copy to the Big Object

When the backup succeeds, the copy starts automatically. The status shows Archiving.

- Reads the same records, 100 at a time.
- Converts each record into one JSON text holding all its filled fields.
- Stores each JSON in one **Archive Record** row, together with the object name, original created date, original record Id, job Id and archive time.
- A record whose JSON is larger than 32,000 characters is not archived. It is counted as failed and noted in the error log.
- For every archived record it also writes **Archive Link** rows, one per parent lookup (see section 6).
- The Big Object reports success or failure per row, and the tool counts both.

**Nothing is deleted in this stage.** When it finishes, the status becomes Archived (or Failed if nothing could be copied).

### 5.4 Stage 3: Delete from the source (admin approved)

After the archive finishes, an admin reviews the counts and clicks **Delete**. This is the only step that removes data.

**Checks before starting:** the job status must be Archived, and at least one record must have been archived.

**What the delete does**

1. Reads source records in groups of 100.
2. For each group, first reads the Big Object to see which of those records really exist in the archive.
3. Deletes only the records found in the archive. A record not found is left untouched and noted in the error log.
4. Permanently removes the deleted records from the Recycle Bin. Without this, storage would not be released for up to 15 days.
5. Sets the status to Deleted, with counts for deleted and skipped records.

Records that failed to archive, for any reason, stay safely in Salesforce.

### 5.5 Viewing archived data

- Choose an object and a date range, then Search.
- The tool reads the Big Object by object name and created date (the index order) and shows up to 200 rows.
- Each row shows the original record Id, created date and a short summary from the first useful field (Subject, Name, Title or Description).
- **View JSON** opens the full record as formatted JSON.

### 5.6 Restoring data

Restore brings archived records back as new records. Every restore starts with a **dry run** that shows what would happen without saving anything.

**Option A: Restore a whole job**

1. On the Archive Data tab, select a job and click **Restore this job**, review the dry run, and confirm. One click is enough.
2. The status becomes Restoring and a background process splits the date range into one window per day.
3. Each window is its own small transaction. It reads the Big Object once for that day, keeps only the rows of this job, and rebuilds them.
4. If a day holds a full page of 1,000 rows, a continuation is queued for the rest of that day and a follow-up process picks it up. Large days are restored fully without extra clicks.
5. At the end, the job shows restored and failed counts, and the status becomes Restored.

**Option B: Restore selected records** (from the viewer or the record page component)

The user selects records, reviews the dry run and confirms. The result appears as a message straight away.

**How a record is rebuilt**

1. The JSON is read back into field values. A row with broken JSON is counted as failed and the others continue.
2. A record is **skipped** if its original still exists, or if it was already restored. This is why restoring twice never creates duplicates.
3. Related records (Owner, Account, Contact and so on) are checked. If one was deleted, or the user is inactive, only that field is left empty and a warning is recorded. The record is still restored.
4. Only writable fields are copied. System and read-only fields are ignored, and values are converted back to the right type.
5. The original record Id is saved in the **Legacy Id** field of the new record.
6. Records are saved with an upsert on Legacy Id. One failed record does not stop the others.
7. **Restored records leave the archive.** After a successful restore, the archive row and the parent link row of each restored record are removed from the Big Object. This is queued as a small background job (a Big Object delete cannot run in the same step as the save). If a restore fails for a record, its archive copy stays.

### 5.7 Cleaning up restored records (optional, admin step)

After a restore, the archived copy stays in the Big Object. It is a safety net, but it also keeps growing the archive with data that is already back in Salesforce. The **cleanup** step removes those redundant archive rows.

**Current state:** the cleanup is built, deployed and tested on the server side, but its button is **hidden in the screen for now**. To show it again, set `SHOW_CLEANUP` to `true` at the top of `lwc/archiveManager/archiveManager.js` and redeploy.

**How to run it (once the button is shown):** select a job in status Deleted or Restored, click **Clean up restored records**, review the dry run, and confirm.

**A row is removed only when all of these are true**

- A record with a Legacy Id equal to the row's original Id exists in Salesforce, so the record really was restored.
- That restored record is **older than the number of days you choose** (default 30, minimum 1). This protects a fresh restore from being cleaned up straight away.

**A row is always kept when**

- It was never restored.
- It was restored, but the restored copy is newer than the chosen number of days.
- The restored copy was deleted again. The archive is then the only copy.

**What it does**

1. The dry run reads a sample of the job's first 1,000 archive rows and shows how many would be removed, and how many are kept and why. Nothing is removed.
2. On confirm, the status becomes Cleaning Up and a background process works through the job in daily windows, with the same continuation logic as the restore.
3. For each window it reads the Big Object once, checks which records have an old enough restored copy, then deletes the matching **parent link rows first** and the **archive rows second**. If a delete fails halfway, the record is still in the archive and restorable from the Viewer.
4. At the end the job shows **Archive Rows Removed**, the status goes back to what it was, and a `CLEANUP:` summary is added to the error log.

**Important:** removed archive rows cannot be recovered. The restored records in Salesforce are not touched. The CSV backup files are not touched either.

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
| Object | Filter by child object (default: all objects) |
| From / To (Created) | Filter by original created date |
| Table | Object, summary, created date, source record Id |
| Restore selected | Dry run popup, then restore (up to 50 at a time) |

**Only archived records are listed.** A row appears only if its record is really gone from Salesforce. There is no Status column.

- If the original record still exists in Salesforce (archived but not deleted), the row is hidden but stays in the archive.
- If the record was restored earlier, its leftover archive and link rows are removed the next time the list is opened.
- Restoring from the list removes the restored records from the archive.

### How it works

1. On load it reads Archive Link by the page record's Id (a fast index lookup).
2. Filters by object and date. The date range is applied in the database when an object is chosen, otherwise in memory.
3. Checks each row against the source object and Legacy Id. Rows whose record exists or was restored are not shown, and restored ones are removed from the archive.
4. On restore it first does all Big Object reads, then rebuilds the records through the same restore logic as the viewer. This respects the rule that no Big Object read can follow a save.
5. After a restore it refreshes the page's standard related lists.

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
| `Archive_Job__c` | Custom object | One record per archive run. Status, counts, estimate, error log, CSV backup files |
| `Archivable_Object__mdt` | Custom metadata | The approved list of objects. Adding an object is a configuration change |
| `Legacy_Id__c` | Text 18 field, External Id, Unique, on 271 of the 341 approved objects (Task and Event share it through the Activity object) | Stores the original Id on a restored record. Makes restore repeatable |

### 8.2 Apex classes

| Class | Role | What it does |
| --- | --- | --- |
| `ArchiveController` | Entry point | Receives every action from the Archive Manager screens, validates and starts the right process |
| `ArchiveRelatedController` | Entry point | Serves the Archived Related Records component: search by parent, dry run and restore |
| `ArchiveService` | Shared helper | Approved-object check, field list, parent lookup fields, summary, date handling, record count, size estimate, job and log updates |
| `ArchiveStore` | Big Object gateway | The only class that reads or writes the Big Objects. Replaced by a mock in tests |
| `ArchiveBackupBatch` | Stage 1 | Creates CSV backup files, then starts Stage 2 |
| `ArchiveBatch` | Stage 2 | Copies records into the Big Object as JSON and writes parent link rows |
| `ArchiveDeleteBatch` | Stage 3 | Deletes only records verified in the archive, empties the Recycle Bin |
| `ArchiveRestoreService` | Restore logic | Rebuilds records from JSON with dry run, duplicate protection and related record checks |
| `ArchiveRestoreBatch` | Restore at scale | Restores a whole job in daily windows with automatic continuation |
| `ArchivePurgeJob` | Restore clean-up | Queued after each restore. Removes the restored records' archive rows and parent link rows from the Big Object |
| `ArchiveCleanupService` | Cleanup logic | Decides which archive rows are safe to remove (restored copy exists and is old enough) and removes them with their link rows |
| `ArchiveCleanupBatch` | Cleanup at scale | Cleans a whole job in daily windows with automatic continuation |
| `ArchiveTest` | Tests | 27 automated tests using a mock Big Object |

**How the classes connect**

```
ArchiveController
  startArchive -> ArchiveBackupBatch -> ArchiveBatch -> ArchiveStore (write, writeLinks)
  startDelete  -> ArchiveDeleteBatch -> ArchiveStore (read)
  startRestore -> ArchiveRestoreBatch -> ArchiveRestoreService -> ArchivePurgeJob (removes restored rows)
  startCleanup -> ArchiveCleanupBatch -> ArchiveCleanupService -> ArchiveStore (read, deleteLinks, deleteRows)
  search / restore selected -> ArchiveStore (read), ArchiveRestoreService

ArchiveRelatedController
  search -> ArchiveStore (readLinks)
  restore -> ArchiveStore (read) -> ArchiveRestoreService -> ArchivePurgeJob

All classes use ArchiveService for shared rules.
```

### 8.3 Screens and access

| Component | Purpose |
| --- | --- |
| `archiveHome` | Container with two tabs: Archive Data and View Archived Data |
| `archiveManager` | Main screen: object and date selection, estimate popup, progress panel, delete and restore, backup file links, recent jobs |
| `archiveViewer` | Search the archive, view JSON, select records and restore them |
| `archivedRelatedList` | Record page component: archived related records, search and restore |
| Archive Manager tab, app and page | A custom tab, a Lightning app and an app page that open the screens |
| `Archive_Admin` permission set | Access to the app, classes, objects and required fields. Assign it to the users who run the tool |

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

### 9.3 Archive Job (custom object)

Auto-number name `AJ-0001`. Fields: Object Name, From Date, To Date, Record Count, Estimated MB, Status, Backed Up Count, Archived Count, Deleted Count, Failed Count, Restored Count, Restore Failed Count, Archive Rows Removed, Error Log.

**Statuses:** Pending, Backing Up, Backed Up, Archiving, Archived, Deleting, Deleted, Restoring, Restored, Cleaning Up, Failed.

---

## 10. Security and Safety Controls

| Control | Where | What it prevents |
| --- | --- | --- |
| Approved object list | Every action | Archiving an object nobody approved |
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

- `classes/` the 10 Apex classes
- `lwc/` the 4 Lightning components
- `objects/` Archive Record, Archive Link, Archive Job, Archivable Object and the Activity field
- `customMetadata/` the approved object records
- `flexipages/`, `tabs/`, `applications/` the Archive Manager page, tab and app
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

- **Unit tests:** 27 tests in `ArchiveTest`, all passing. They cover estimates, the allow-list, date validation, each stage, failed writes, the delete safety check, restore (job and selected), type conversion, idempotent restore, parent link writing, link failure handling, the related records search and restore, removal of restored records from the archive, hiding of existing or restored records, and the cleanup rules (only old restored rows are removed, recent and unrestored rows are kept, a record deleted again keeps its archive, bad input is refused).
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
- **No reports, flows or list views** on archived data.
- **Rows cannot be edited or deleted** the normal way.

### 13.2 Row and size limits

| Area | Limit | Reason |
| --- | --- | --- |
| Viewer search | 200 rows at a time | Page speed and Salesforce memory limits. Narrow the date range to see more |
| Restore selected (viewer) | 200 records | Salesforce save limits |
| Record page component | 200 rows shown, 50 selected, 2,000 links read per search | Same limits. Choose an object to narrow a very large parent |
| Restore of a whole job | 1,000 rows per read, automatic continuation | Each window must stay in one transaction. Large jobs are fully restored in several rounds |
| Restore date range | About 10 years in one job | Batch limits |
| One record in the archive | 32,000 characters of JSON | Larger records are not archived, stay in Salesforce, and are listed in the error log |
| Delete verification | Up to 2,000 archive rows per group of 100 | If a time window is crowded, some records are skipped, never deleted by mistake. Run delete again |
| Same timestamp | More than 1,000 archived records with the exact same created time | The continuation cannot move forward, and a note is written to the log |

### 13.3 Restore behaviour

- Restored records are **new records** with a new Id and a new Created Date. The original Id is kept in Legacy Id. Keeping original dates needs the Set Audit Fields permission.
- **Triggers, flows and automation run** on restored records.
- **Child records and files are not restored.** Only the archived record itself returns.
- **Missing related records are cleared**, with a warning.
- **Restored records are removed from the archive.** After a successful restore their archive and link rows are deleted (queued job, a few seconds later). The archive no longer holds them, so a second restore of the same record is not possible. The CSV backup files are not touched. Because of this, the separate cleanup step (5.7) is rarely needed.
- **Restore needs the Legacy Id field.** It exists on 271 of the 341 approved objects. The other 70 (listed in section 8.4) cannot have custom fields, so they can be archived and deleted but not restored. Restore stops with a clear message for them.
- **Cleanup is permanent and needs the Legacy Id field.** It removes archive rows (and their parent link rows) only for records that were restored and are old enough. Those rows cannot be recovered, and restoring the same job again later finds fewer rows. The dry run is based on a sample of the job's first 1,000 archive rows, while the real run covers the whole job. Restoring selected records does not update the job's counts, but cleanup still recognises those records as restored.
- **A whole-job restore reuses the same Archive Job.** Its restored and failed counts show the latest restore only. Restoring selected records does not create a job record.

### 13.4 Object scope

- Deleting a parent record also deletes its children in Salesforce. For example, deleting an Account removes its Contacts and Opportunities, but only the Account is archived. Objects with children need special care.
- Managed package objects may be blocked by package rules or triggers. Any failure appears in the job's error log.

### 13.5 Archived Related Records component

- **Only records archived after the component was added have link rows.** Earlier archives can be found only in the Viewer, unless a backfill is run.
- If the parent was deleted too, a restored child comes back without its parent link. If the parent is later restored, it gets a new Id, so the old link rows no longer match it.

### 13.6 Other

- The size is an estimate (about 2 KB per record).
- CSV backups use file storage. They are small but not free, and old ones should be reviewed.
- The Recycle Bin purge is permanent. After Stage 3 the only copies are the Big Object and the CSV backup.

---

## 14. Before Production

- [ ] Remove from the approved list the 70 objects that cannot have a Legacy Id field (section 8.4), unless losing the ability to restore them is acceptable.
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
