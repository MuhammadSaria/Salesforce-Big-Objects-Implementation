public with sharing class ArchiveController {
    static final Set<String> ACTIVE_STATUSES = new Set<String>{
        'Pending', 'Selecting', 'Backing Up', 'Archiving', 'Cleaning Manifest', 'Deleting', 'Restoring', 'Cleaning Up'
    };
    static final Set<String> RESTORABLE_STATUSES = new Set<String>{ 'Archived', 'Deleted', 'Restored' };
    static final Set<String> CLEANABLE_STATUSES = new Set<String>{ 'Deleted', 'Restored' };
    static final Integer DEFAULT_CLEANUP_DAYS = 30;
    static final Integer MAX_CLEANUP_DAYS = 3650;
    static final Integer MAX_SELECTED = 200;
    static final Integer DRY_RUN_SAMPLE = 1000;
    static final Integer PREVIEW_LIMIT = 10;
    static final Integer VIEWER_LIMIT = 200;
    static final Integer JOB_SCAN_ROUNDS = 5;

    public class Option implements Comparable {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        public Option(String label, String value) {
            this.label = label;
            this.value = value;
        }
        public Integer compareTo(Object other) {
            return label.compareTo(((Option) other).label);
        }
    }

    public class PreviewRow {
        @AuraEnabled public String recordId;
        @AuraEnabled public Datetime createdDate;
        @AuraEnabled public String summary;
    }

    public class EstimateResult {
        @AuraEnabled public Integer recordCount;
        @AuraEnabled public Decimal estimatedMb;
        @AuraEnabled public String objectLabel;
        @AuraEnabled public List<PreviewRow> previewRows = new List<PreviewRow>();
    }

    public class BackupFile {
        @AuraEnabled public Id documentId;
        @AuraEnabled public String title;
    }

    public class ArchivedRow {
        @AuraEnabled public String recordId;
        @AuraEnabled public Datetime createdDate;
        @AuraEnabled public String summary;
        @AuraEnabled public String json;
    }

    public class ArchivePage {
        @AuraEnabled public List<ArchivedRow> rows = new List<ArchivedRow>();
        @AuraEnabled public Boolean hasMore = false;
        @AuraEnabled public Datetime nextCreatedDate;
        @AuraEnabled public String nextRecordId;
    }

    // ────────── filterable fields (new) ──────────

    @AuraEnabled(cacheable=true)
    public static List<ArchiveFilterService.FieldInfo> getFilterableFields(String objectName) {
        return ArchiveFilterService.getFilterableFields(objectName);
    }

    // ────────── archivable objects ──────────

    @AuraEnabled(cacheable=true)
    public static List<Option> getArchivableObjects() {
        List<Option> opts = new List<Option>();
        Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
        for (String n : ArchiveService.allowedObjects()) {
            Schema.SObjectType t = gd.get(n);
            if (t != null) {
                Schema.DescribeSObjectResult d = t.getDescribe();
                opts.add(new Option(d.getLabel(), d.getName()));
            }
        }
        opts.sort();
        return opts;
    }

    // ────────── estimate (optional dates + dynamic filters + sample preview) ──────────

    @AuraEnabled
    public static EstimateResult getEstimate(String objectName, Date fromDate, Date toDate, String filtersJson) {
        try {
            Schema.DescribeSObjectResult d = ArchiveService.describe(objectName);
            ArchiveFilterService.FilterConfig config = ArchiveFilterService.deserialize(filtersJson);
            ArchiveService.validateCriteria(fromDate, toDate, config);
            EstimateResult r = new EstimateResult();
            r.objectLabel = d.getLabel();
            r.recordCount = ArchiveService.countRecordsFiltered(objectName, fromDate, toDate, config);
            r.estimatedMb = ArchiveService.estimateMb(r.recordCount);
            if (r.recordCount > 0) {
                for (SObject rec : ArchiveService.previewRecordsFiltered(
                    objectName, fromDate, toDate, config, PREVIEW_LIMIT
                )) {
                    PreviewRow row = new PreviewRow();
                    row.recordId = String.valueOf(rec.get('Id'));
                    row.createdDate = (Datetime) rec.get('CreatedDate');
                    row.summary = ArchiveService.summaryOf(d.getName(), rec.getPopulatedFieldsAsMap());
                    r.previewRows.add(row);
                }
            }
            return r;
        } catch (Exception e) {
            throw aura(e);
        }
    }

    // ────────── start archive ──────────

    @AuraEnabled
    public static Id startArchive(String objectName, Date fromDate, Date toDate, String filtersJson) {
        try {
            ArchiveService.requireArchiveAdmin();
            Schema.DescribeSObjectResult d = ArchiveService.describe(objectName);
            if (!d.isDeletable()) {
                throw new ArchiveService.ArchiveException('You do not have delete permission on ' + d.getName());
            }
            ArchiveService.validateArchivableForWrite(d);
            ensureNotBusy(d.getName());
            ArchiveFilterService.FilterConfig config = ArchiveFilterService.deserialize(filtersJson);
            ArchiveService.validateCriteria(fromDate, toDate, config);
            ArchiveFilterService.buildConditionExpression(d.getName(), config, new Map<String, Object>());
            String savedFilters = JSON.serialize(config);
            if (savedFilters.length() > 32000) {
                throw new ArchiveService.ArchiveException('Filter criteria are too large to save on the archive job.');
            }
            Archive_Job__c job = new Archive_Job__c(
                Object_Name__c   = d.getName(),
                From_Date__c     = fromDate,
                To_Date__c       = toDate,
                Filter_JSON__c   = savedFilters,
                Status__c        = 'Selecting'
            );
            insert job;
            Database.executeBatch(
                new ArchiveSelectionBatch(job.Id, d.getName(), fromDate, toDate, savedFilters), 200
            );
            return job.Id;
        } catch (Exception e) {
            throw aura(e);
        }
    }

    // ────────── start delete ──────────

    @AuraEnabled
    public static void startDelete(Id jobId) {
        try {
            ArchiveService.requireArchiveAdmin();
            Archive_Job__c job = [
                SELECT Id, Object_Name__c, From_Date__c, To_Date__c,
                       Status__c, Archived_Count__c
                FROM Archive_Job__c WHERE Id = :jobId FOR UPDATE
            ];
            Schema.DescribeSObjectResult d = ArchiveService.describe(job.Object_Name__c);
            if (!d.isDeletable()) {
                throw new ArchiveService.ArchiveException('You do not have delete permission on ' + d.getName());
            }
            ensureNotBusy(d.getName());
            if (job.Status__c != 'Archived') {
                throw new ArchiveService.ArchiveException('Job must be in Archived status before deleting source records.');
            }
            if (job.Archived_Count__c == null || job.Archived_Count__c == 0) {
                throw new ArchiveService.ArchiveException('Nothing was archived, nothing to delete.');
            }
            ArchiveService.updateJob(jobId, new Map<String, Object>{ 'Status__c' => 'Deleting' });
            Database.executeBatch(
                new ArchiveDeleteBatch(job.Id, job.Object_Name__c, job.From_Date__c, job.To_Date__c), 50
            );
        } catch (Exception e) {
            throw aura(e);
        }
    }

    // ────────── job queries ──────────

    @AuraEnabled
    public static Archive_Job__c getJob(Id jobId) {
        return [
            SELECT Id, Name, Object_Name__c, From_Date__c, To_Date__c, Record_Count__c, Estimated_MB__c,
                   Status__c, Backed_Up_Count__c, Archived_Count__c, Deleted_Count__c, Failed_Count__c,
                   Restored_Count__c, Restore_Failed_Count__c, Purged_Count__c, Error_Log__c,
                   Filter_JSON__c
            FROM Archive_Job__c WHERE Id = :jobId
        ];
    }

    @AuraEnabled
    public static List<Archive_Job__c> getRecentJobs() {
        return [
            SELECT Id, Name, Object_Name__c, From_Date__c, To_Date__c, Record_Count__c, Estimated_MB__c,
                   Status__c, Backed_Up_Count__c, Archived_Count__c, Deleted_Count__c, Failed_Count__c,
                   Restored_Count__c, Filter_JSON__c
            FROM Archive_Job__c ORDER BY CreatedDate DESC LIMIT 200
        ];
    }

    static final Set<String> SYSTEM_CASCADE_CHILDREN = new Set<String>{
        'ContentDocumentLink', 'TopicAssignment', 'EntitySubscription',
        'AttachedContentDocument', 'AttachedContentNote', 'CombinedAttachment',
        'FlowRecordRelation', 'NetworkActivityAudit', 'ProcessInstance',
        'ProcessInstanceHistory', 'RecordAction', 'RecordActionHistory'
    };

    /** Returns labels of business child objects that cascade-delete when parent records are deleted. */
    @AuraEnabled(cacheable=true)
    public static List<String> getCascadeDeleteChildren(String objectName) {
        try {
            Schema.DescribeSObjectResult d = ArchiveService.describe(objectName);
            Set<String> seen = new Set<String>();
            List<String> labels = new List<String>();
            for (Schema.ChildRelationship cr : d.getChildRelationships()) {
                if (!cr.isCascadeDelete()) {
                    continue;
                }
                Schema.DescribeSObjectResult cd = cr.getChildSObject().getDescribe();
                String childApi = cd.getName();
                if (!cd.isAccessible() || !cd.isQueryable() || !cd.isDeletable()
                    || SYSTEM_CASCADE_CHILDREN.contains(childApi)
                    || childApi.endsWith('History') || childApi.endsWith('Share')
                    || childApi.endsWith('Feed') || childApi.endsWith('ChangeEvent')) {
                    continue;
                }
                String label = cd.getLabel();
                if (seen.add(label)) {
                    labels.add(label);
                }
            }
            labels.sort();
            return labels;
        } catch (Exception e) {
            throw aura(e);
        }
    }

    /** Recovers a job stuck in an active status when no Archive Apex batch is actually running. */
    @AuraEnabled
    public static Archive_Job__c resetStuckJob(Id jobId) {
        try {
            ArchiveService.requireArchiveAdmin();
            if (jobId == null) {
                throw new ArchiveService.ArchiveException('Select an archive job.');
            }
            Archive_Job__c job = [
                SELECT Id, Status__c, Archived_Count__c, Deleted_Count__c, Error_Log__c
                FROM Archive_Job__c WHERE Id = :jobId FOR UPDATE
            ];
            if (!ACTIVE_STATUSES.contains(job.Status__c)) {
                throw new ArchiveService.ArchiveException(
                    'Job is not in an active/stuck status (current: ' + job.Status__c + ').');
            }
            Integer running = [
                SELECT COUNT() FROM AsyncApexJob
                WHERE JobType = 'BatchApex'
                  AND Status IN ('Holding', 'Queued', 'Preparing', 'Processing')
                  AND ApexClass.Name IN (
                      'ArchiveSelectionBatch', 'ArchiveBackupBatch', 'ArchiveBatch',
                      'ArchiveDeleteBatch', 'ArchiveRestoreBatch', 'ArchiveCleanupBatch',
                      'ArchiveSelectionCleanupBatch'
                  )
            ];
            if (running > 0) {
                throw new ArchiveService.ArchiveException(
                    'An archive batch job is still running in Apex Jobs. Wait for it to finish or abort it in Setup > Apex Jobs before resetting.'
                );
            }
            String nextStatus;
            if (job.Status__c == 'Deleting'
                && (job.Deleted_Count__c == null || job.Deleted_Count__c == 0)
                && job.Archived_Count__c != null && job.Archived_Count__c > 0) {
                nextStatus = 'Archived';
            } else if (job.Status__c == 'Restoring' || job.Status__c == 'Cleaning Up') {
                nextStatus = (job.Deleted_Count__c != null && job.Deleted_Count__c > 0) ? 'Deleted' : 'Archived';
            } else {
                nextStatus = 'Failed';
            }
            String note = 'MANUAL RESET: Reset from "' + job.Status__c + '" to "' + nextStatus
                + '" by ' + UserInfo.getName() + ' at ' + Datetime.now().formatGmt('yyyy-MM-dd HH:mm:ss') + ' GMT.';
            ArchiveService.updateJob(jobId, new Map<String, Object>{
                'Status__c' => nextStatus,
                'Error_Log__c' => ArchiveService.appendLog(job.Error_Log__c, note)
            });
            return getJob(jobId);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    // ---------- restore ----------

    /** Dry run for a whole job, based on a sample of its first archived records. */
    @AuraEnabled
    public static ArchiveRestoreService.Result restoreDryRunJob(Id jobId) {
        try {
            ArchiveService.requireArchiveAdmin();
            Archive_Job__c job = getRestorableJob(jobId, false);
            String apiName = ArchiveService.describe(job.Object_Name__c).getName();
            List<Archive_Record__b> rows = readJobSample(
                apiName, jobId, job.From_Date__c, job.To_Date__c, DRY_RUN_SAMPLE
            );
            return ArchiveRestoreService.process(apiName, rows, true);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    @AuraEnabled
    public static void startRestore(Id jobId) {
        try {
            ArchiveService.requireArchiveAdmin();
            Archive_Job__c job = getRestorableJob(jobId, true);
            Schema.DescribeSObjectResult d = ArchiveService.describe(job.Object_Name__c);
            if (!d.isCreateable()) {
                throw new ArchiveService.ArchiveException('You do not have create permission on ' + d.getName());
            }
            Schema.SObjectField legacyF = d.fields.getMap().get(ArchiveRestoreService.LEGACY_FIELD.toLowerCase());
            if (legacyF == null || !legacyF.getDescribe().isCreateable() || !legacyF.getDescribe().isUpdateable()) {
                throw new ArchiveService.ArchiveException(
                    d.getName() + ' has no writable ' + ArchiveRestoreService.LEGACY_FIELD + ' field for restore.');
            }
            ensureNotBusy(d.getName());
            ArchiveService.updateJob(jobId, new Map<String, Object>{ 'Status__c' => 'Restoring' });
            Database.executeBatch(
                new ArchiveRestoreBatch(job.Id, job.Object_Name__c, job.From_Date__c, job.To_Date__c, job.Status__c), 50);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    // ---------- cleanup of restored archive rows ----------

    /** Dry run for a whole job, based on a sample of its first archived rows. Nothing is removed. */
    @AuraEnabled
    public static ArchiveCleanupService.Result cleanupDryRunJob(Id jobId, Integer days) {
        try {
            ArchiveService.requireArchiveAdmin();
            Integer d = cleanupDays(days);
            Archive_Job__c job = getCleanableJob(jobId, false);
            String apiName = ArchiveService.describe(job.Object_Name__c).getName();
            List<Archive_Record__b> rows = readJobSample(
                apiName, jobId, job.From_Date__c, job.To_Date__c, DRY_RUN_SAMPLE
            );
            return ArchiveCleanupService.process(apiName, rows, Datetime.now().addDays(-d), true);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    @AuraEnabled
    public static void startCleanup(Id jobId, Integer days) {
        try {
            ArchiveService.requireArchiveAdmin();
            Integer d = cleanupDays(days);
            Archive_Job__c job = getCleanableJob(jobId, true);
            ensureNotBusy(ArchiveService.describe(job.Object_Name__c).getName());
            Long cutoffMs = Datetime.now().addDays(-d).getTime();
            ArchiveService.updateJob(jobId, new Map<String, Object>{ 'Status__c' => 'Cleaning Up' });
            Database.executeBatch(new ArchiveCleanupBatch(
                job.Id, job.Object_Name__c, job.From_Date__c, job.To_Date__c, cutoffMs, job.Status__c), 200);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    static Integer cleanupDays(Integer days) {
        Integer d = days == null ? DEFAULT_CLEANUP_DAYS : days;
        if (d < 1 || d > MAX_CLEANUP_DAYS) {
            throw new ArchiveService.ArchiveException('Days must be between 1 and ' + MAX_CLEANUP_DAYS + '.');
        }
        return d;
    }

    static Archive_Job__c getCleanableJob(Id jobId, Boolean lockRow) {
        Archive_Job__c job = lockRow
            ? [SELECT Id, Object_Name__c, From_Date__c, To_Date__c, Status__c FROM Archive_Job__c WHERE Id = :jobId FOR UPDATE]
            : [SELECT Id, Object_Name__c, From_Date__c, To_Date__c, Status__c FROM Archive_Job__c WHERE Id = :jobId];
        if (!CLEANABLE_STATUSES.contains(job.Status__c)) {
            throw new ArchiveService.ArchiveException(
                'Only jobs in Deleted or Restored status can be cleaned up (current: ' + job.Status__c + ').');
        }
        return job;
    }

    @AuraEnabled
    public static ArchiveRestoreService.Result dryRunSelected(
        String objectName, List<String> recordIds, Date fromDate, Date toDate
    ) {
        try {
            ArchiveService.requireArchiveAdmin();
            return ArchiveRestoreService.process(objectName, selectedRows(objectName, recordIds, fromDate, toDate), true);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    @AuraEnabled
    public static ArchiveRestoreService.Result restoreSelected(
        String objectName, List<String> recordIds, Date fromDate, Date toDate
    ) {
        try {
            ArchiveService.requireArchiveAdmin();
            return ArchiveRestoreService.process(objectName, selectedRows(objectName, recordIds, fromDate, toDate), false);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    @AuraEnabled
    public static ArchiveRestoreService.Result dryRunSelectedKeys(String objectName, List<String> keys) {
        try {
            ArchiveService.requireArchiveAdmin();
            return ArchiveRestoreService.process(objectName, selectedRowsByKeys(objectName, keys), true);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    @AuraEnabled
    public static ArchiveRestoreService.Result restoreSelectedKeys(String objectName, List<String> keys) {
        try {
            ArchiveService.requireArchiveAdmin();
            return ArchiveRestoreService.process(objectName, selectedRowsByKeys(objectName, keys), false);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    static List<Archive_Record__b> selectedRowsByKeys(String objectName, List<String> keys) {
        if (keys == null || keys.isEmpty()) {
            throw new ArchiveService.ArchiveException('Select at least one record.');
        }
        if (keys.size() > MAX_SELECTED) {
            throw new ArchiveService.ArchiveException('Select at most ' + MAX_SELECTED + ' records at a time.');
        }
        String apiName = ArchiveService.describe(objectName).getName();
        Map<String, Datetime> wantedKeyMap = new Map<String, Datetime>();
        Set<Datetime> createdDates = new Set<Datetime>();
        for (String key : keys) {
            List<String> parts = key == null ? new List<String>() : key.split('\\|');
            if (parts.size() != 2 || String.isBlank(parts[1])) {
                throw new ArchiveService.ArchiveException('Invalid selected record key.');
            }
            Datetime dt = Datetime.newInstance(Long.valueOf(parts[0]));
            wantedKeyMap.put(parts[1], dt);
            createdDates.add(dt);
        }
        List<Archive_Record__b> bulkRows = ArchiveStore.instance.readByCreatedDates(apiName, createdDates, 2000);
        Boolean capped = bulkRows.size() >= 2000;
        List<Archive_Record__b> out = new List<Archive_Record__b>();
        Set<String> foundIds = new Set<String>();
        for (Archive_Record__b r : bulkRows) {
            if (wantedKeyMap.containsKey(r.Record_Id__c) && foundIds.add(r.Record_Id__c)) {
                out.add(r);
            }
        }
        if (capped) {
            for (String rid : wantedKeyMap.keySet()) {
                if (foundIds.contains(rid)) {
                    continue;
                }
                List<Archive_Record__b> exact = ArchiveStore.instance.readOne(apiName, wantedKeyMap.get(rid), rid);
                if (!exact.isEmpty()) {
                    out.add(exact[0]);
                }
            }
        }
        return out;
    }

    static List<Archive_Record__b> selectedRows(String objectName, List<String> recordIds, Date fromDate, Date toDate) {
        validateDates(fromDate, toDate);
        if (recordIds == null || recordIds.isEmpty()) {
            throw new ArchiveService.ArchiveException('Select at least one record.');
        }
        if (recordIds.size() > MAX_SELECTED) {
            throw new ArchiveService.ArchiveException('Select at most ' + MAX_SELECTED + ' records at a time.');
        }
        String apiName = ArchiveService.describe(objectName).getName();
        Set<String> wanted = new Set<String>(recordIds);
        List<Archive_Record__b> rows = new List<Archive_Record__b>();
        for (Archive_Record__b r : ArchiveStore.instance.read(apiName, ArchiveService.startOf(fromDate),
                ArchiveService.endInclusive(toDate), 2000)) {
            if (wanted.contains(r.Record_Id__c)) {
                rows.add(r);
            }
        }
        return rows;
    }

    static Archive_Job__c getRestorableJob(Id jobId, Boolean lockRow) {
        Archive_Job__c job = lockRow
            ? [SELECT Id, Object_Name__c, From_Date__c, To_Date__c, Status__c FROM Archive_Job__c WHERE Id = :jobId FOR UPDATE]
            : [SELECT Id, Object_Name__c, From_Date__c, To_Date__c, Status__c FROM Archive_Job__c WHERE Id = :jobId];
        if (!RESTORABLE_STATUSES.contains(job.Status__c)) {
            throw new ArchiveService.ArchiveException(
                'Only jobs in Archived, Deleted or Restored status can be restored (current: ' + job.Status__c + ').');
        }
        return job;
    }

    static List<Archive_Record__b> readJobSample(
        String apiName, Id jobId, Date fromDate, Date toDate, Integer targetRows
    ) {
        List<Archive_Record__b> matched = new List<Archive_Record__b>();
        if (fromDate == null || toDate == null) {
            return matched;
        }
        Datetime fromDt = ArchiveService.startOf(fromDate);
        Datetime toDt = ArchiveService.endInclusive(toDate);
        String jobStr = String.valueOf(jobId);
        Datetime curDate;
        String curId;
        for (Integer round = 0; round < JOB_SCAN_ROUNDS && matched.size() < targetRows; round++) {
            List<Archive_Record__b> raw = curDate == null
                ? ArchiveStore.instance.read(apiName, fromDt, toDt, targetRows)
                : ArchiveStore.instance.readAfter(apiName, curDate, curId, toDt, targetRows);
            if (raw.isEmpty()) {
                break;
            }
            for (Archive_Record__b r : raw) {
                curDate = r.Created_Date__c;
                curId = r.Record_Id__c;
                if (r.Job_Id__c == jobStr) {
                    matched.add(r);
                    if (matched.size() >= targetRows) {
                        break;
                    }
                }
            }
            if (raw.size() < targetRows) {
                break;
            }
        }
        return matched;
    }

    static void ensureNotBusy(String apiName) {
        Integer busy = [
            SELECT COUNT() FROM Archive_Job__c
            WHERE Object_Name__c = :apiName AND Status__c IN :ACTIVE_STATUSES
        ];
        if (busy > 0) {
            throw new ArchiveService.ArchiveException('Another job for ' + apiName + ' is still running.');
        }
    }

    @AuraEnabled
    public static List<BackupFile> getBackupFiles(Id jobId) {
        List<BackupFile> files = new List<BackupFile>();
        for (ContentDocumentLink l : [
            SELECT ContentDocumentId, ContentDocument.Title
            FROM ContentDocumentLink WHERE LinkedEntityId = :jobId
        ]) {
            BackupFile f = new BackupFile();
            f.documentId = l.ContentDocumentId;
            f.title = l.ContentDocument.Title;
            files.add(f);
        }
        return files;
    }

    @AuraEnabled
    public static ArchivePage searchArchive(
        String objectName, Date fromDate, Date toDate, Datetime afterDate, String afterRecordId
    ) {
        try {
            ArchiveService.requireArchiveAdmin();
            validateDates(fromDate, toDate);
            String apiName = ArchiveService.describe(objectName).getName();
            Datetime fromDt = ArchiveService.startOf(fromDate);
            Datetime toDt = ArchiveService.endInclusive(toDate);
            if ((afterDate == null && !String.isBlank(afterRecordId))
                || (afterDate != null && String.isBlank(afterRecordId))) {
                throw new ArchiveService.ArchiveException('Invalid archive page cursor.');
            }
            if (afterDate != null && (afterDate < fromDt || afterDate > toDt)) {
                throw new ArchiveService.ArchiveException('Archive page cursor is outside the selected date range.');
            }

            List<Archive_Record__b> archivedRows = afterDate == null
                ? ArchiveStore.instance.read(apiName, fromDt, toDt, VIEWER_LIMIT + 1)
                : ArchiveStore.instance.readAfter(apiName, afterDate, afterRecordId, toDt, VIEWER_LIMIT + 1);
            ArchivePage page = new ArchivePage();
            page.hasMore = archivedRows.size() > VIEWER_LIMIT;
            Integer visibleCount = archivedRows.size();
            if (visibleCount > VIEWER_LIMIT) {
                visibleCount = VIEWER_LIMIT;
            }
            for (Integer i = 0; i < visibleCount; i++) {
                Archive_Record__b a = archivedRows[i];
                ArchivedRow r = new ArchivedRow();
                r.recordId = a.Record_Id__c;
                r.createdDate = a.Created_Date__c;
                r.json = a.Data__c;
                r.summary = summarize(a.Data__c);
                page.rows.add(r);
            }
            if (page.hasMore) {
                Archive_Record__b lastVisible = archivedRows[visibleCount - 1];
                page.nextCreatedDate = lastVisible.Created_Date__c;
                page.nextRecordId = lastVisible.Record_Id__c;
            }
            return page;
        } catch (Exception e) {
            throw aura(e);
        }
    }

    /**
     * Searches archived rows belonging to a specific Archive Job.
     * Scans the job's index range in bounded rounds and keeps only rows for that job.
     */
    @AuraEnabled
    public static ArchivePage searchArchiveByJob(Id jobId, Datetime afterDate, String afterRecordId) {
        try {
            ArchiveService.requireArchiveAdmin();
            if (jobId == null) {
                throw new ArchiveService.ArchiveException('Select an archive job.');
            }
            Archive_Job__c job = [
                SELECT Id, Object_Name__c, From_Date__c, To_Date__c
                FROM Archive_Job__c WHERE Id = :jobId
            ];
            validateDates(job.From_Date__c, job.To_Date__c);
            String apiName = ArchiveService.describe(job.Object_Name__c).getName();
            Datetime fromDt = ArchiveService.startOf(job.From_Date__c);
            Datetime toDt = ArchiveService.endInclusive(job.To_Date__c);
            if ((afterDate == null && !String.isBlank(afterRecordId))
                || (afterDate != null && String.isBlank(afterRecordId))) {
                throw new ArchiveService.ArchiveException('Invalid archive page cursor.');
            }
            if (afterDate != null && (afterDate < fromDt || afterDate > toDt)) {
                throw new ArchiveService.ArchiveException('Archive page cursor is outside the job date range.');
            }

            String jobStr = String.valueOf(jobId);
            Datetime curDate = afterDate;
            String curId = afterRecordId;
            List<Archive_Record__b> matched = new List<Archive_Record__b>();
            Boolean moreInIndex = false;
            Integer batchSize = VIEWER_LIMIT + 1;

            for (Integer round = 0; round < JOB_SCAN_ROUNDS && matched.size() <= VIEWER_LIMIT; round++) {
                List<Archive_Record__b> raw = curDate == null
                    ? ArchiveStore.instance.read(apiName, fromDt, toDt, batchSize)
                    : ArchiveStore.instance.readAfter(apiName, curDate, curId, toDt, batchSize);
                if (raw.isEmpty()) {
                    moreInIndex = false;
                    break;
                }
                for (Archive_Record__b a : raw) {
                    curDate = a.Created_Date__c;
                    curId = a.Record_Id__c;
                    if (a.Job_Id__c == jobStr) {
                        matched.add(a);
                        if (matched.size() > VIEWER_LIMIT) {
                            break;
                        }
                    }
                }
                moreInIndex = raw.size() == batchSize;
                if (!moreInIndex) {
                    break;
                }
            }

            ArchivePage page = new ArchivePage();
            Boolean overflow = matched.size() > VIEWER_LIMIT;
            Integer visibleCount = overflow ? VIEWER_LIMIT : matched.size();
            for (Integer i = 0; i < visibleCount; i++) {
                Archive_Record__b a = matched[i];
                ArchivedRow r = new ArchivedRow();
                r.recordId = a.Record_Id__c;
                r.createdDate = a.Created_Date__c;
                r.json = a.Data__c;
                r.summary = summarize(a.Data__c);
                page.rows.add(r);
            }
            page.hasMore = overflow || moreInIndex;
            if (page.hasMore) {
                if (overflow) {
                    Archive_Record__b lastVisible = matched[visibleCount - 1];
                    page.nextCreatedDate = lastVisible.Created_Date__c;
                    page.nextRecordId = lastVisible.Record_Id__c;
                } else {
                    page.nextCreatedDate = curDate;
                    page.nextRecordId = curId;
                }
            }
            return page;
        } catch (Exception e) {
            throw aura(e);
        }
    }

    // ---------- helpers ----------

    @TestVisible
    static String summarize(String json) {
        if (String.isBlank(json)) {
            return '';
        }
        try {
            Map<String, Object> m = (Map<String, Object>) System.JSON.deserializeUntyped(json);
            for (String k : new List<String>{ 'Subject', 'Name', 'Title', 'Description' }) {
                if (m.get(k) != null) {
                    return String.valueOf(m.get(k)).abbreviate(120);
                }
            }
        } catch (Exception e) {
            // fall through to raw text
        }
        return json.abbreviate(120);
    }

    static void validateDates(Date fromDate, Date toDate) {
        if (fromDate == null || toDate == null) {
            throw new ArchiveService.ArchiveException('Please select both From and To dates.');
        }
        if (fromDate > toDate) {
            throw new ArchiveService.ArchiveException('From date cannot be after To date.');
        }
    }

    static AuraHandledException aura(Exception e) {
        AuraHandledException ex = new AuraHandledException(e.getMessage());
        ex.setMessage(e.getMessage());
        return ex;
    }
}
