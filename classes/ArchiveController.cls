public with sharing class ArchiveController {
    static final Set<String> ACTIVE_STATUSES = new Set<String>{
        'Pending', 'Backing Up', 'Archiving', 'Deleting', 'Restoring', 'Cleaning Up'
    };
    static final Set<String> RESTORABLE_STATUSES = new Set<String>{ 'Archived', 'Deleted', 'Restored' };
    static final Set<String> CLEANABLE_STATUSES = new Set<String>{ 'Deleted', 'Restored' };
    static final Integer DEFAULT_CLEANUP_DAYS = 30;
    static final Integer MAX_CLEANUP_DAYS = 3650;
    static final Integer MAX_RESTORE_DAYS = 3660;
    static final Integer MAX_SELECTED = 200;
    static final Integer DRY_RUN_SAMPLE = 1000;
    static final Integer VIEWER_LIMIT = 200;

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

    public class EstimateResult {
        @AuraEnabled public Integer recordCount;
        @AuraEnabled public Decimal estimatedMb;
        @AuraEnabled public String objectLabel;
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

    @AuraEnabled(cacheable=true)
    public static List<Option> getArchivableObjects() {
        List<Option> opts = new List<Option>();
        Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
        for (String n : ArchiveService.allowedObjects()) {
            Schema.SObjectType t = gd.get(n);
            if (t != null) {
                Schema.DescribeSObjectResult d = t.getDescribe();
                opts.add(new Option(d.getLabel() + ' (' + d.getName() + ')', d.getName()));
            }
        }
        opts.sort();
        return opts;
    }

    @AuraEnabled
    public static EstimateResult getEstimate(String objectName, Date fromDate, Date toDate) {
        try {
            validateDates(fromDate, toDate);
            Schema.DescribeSObjectResult d = ArchiveService.describe(objectName);
            EstimateResult r = new EstimateResult();
            r.objectLabel = d.getLabel();
            r.recordCount = ArchiveService.countRecords(objectName, fromDate, toDate);
            r.estimatedMb = ArchiveService.estimateMb(r.recordCount);
            return r;
        } catch (Exception e) {
            throw aura(e);
        }
    }

    @AuraEnabled
    public static Id startArchive(String objectName, Date fromDate, Date toDate) {
        try {
            validateDates(fromDate, toDate);
            Schema.DescribeSObjectResult d = ArchiveService.describe(objectName);
            if (!d.isDeletable()) {
                throw new ArchiveService.ArchiveException('You do not have delete permission on ' + d.getName());
            }
            Integer busy = [
                SELECT COUNT() FROM Archive_Job__c
                WHERE Object_Name__c = :d.getName() AND Status__c IN :ACTIVE_STATUSES
            ];
            if (busy > 0) {
                throw new ArchiveService.ArchiveException('Another job for ' + d.getName() + ' is still running.');
            }
            Integer cnt = ArchiveService.countRecords(objectName, fromDate, toDate);
            if (cnt == 0) {
                throw new ArchiveService.ArchiveException('No records found in this date range.');
            }
            Archive_Job__c job = new Archive_Job__c(
                Object_Name__c = d.getName(),
                From_Date__c = fromDate,
                To_Date__c = toDate,
                Record_Count__c = cnt,
                Estimated_MB__c = ArchiveService.estimateMb(cnt),
                Status__c = 'Backing Up'
            );
            insert job;
            Database.executeBatch(new ArchiveBackupBatch(job.Id, d.getName(), fromDate, toDate), 200);
            return job.Id;
        } catch (Exception e) {
            throw aura(e);
        }
    }

    @AuraEnabled
    public static void startDelete(Id jobId) {
        try {
            Archive_Job__c job = [
                SELECT Id, Object_Name__c, From_Date__c, To_Date__c, Status__c, Archived_Count__c
                FROM Archive_Job__c WHERE Id = :jobId
            ];
            if (job.Status__c != 'Archived') {
                throw new ArchiveService.ArchiveException('Job must be in Archived status before deleting source records.');
            }
            if (job.Archived_Count__c == null || job.Archived_Count__c == 0) {
                throw new ArchiveService.ArchiveException('Nothing was archived, nothing to delete.');
            }
            ArchiveService.updateJob(jobId, new Map<String, Object>{ 'Status__c' => 'Deleting' });
            Database.executeBatch(
                new ArchiveDeleteBatch(job.Id, job.Object_Name__c, job.From_Date__c, job.To_Date__c), 100);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    @AuraEnabled
    public static Archive_Job__c getJob(Id jobId) {
        return [
            SELECT Id, Name, Object_Name__c, From_Date__c, To_Date__c, Record_Count__c, Estimated_MB__c,
                   Status__c, Backed_Up_Count__c, Archived_Count__c, Deleted_Count__c, Failed_Count__c,
                   Restored_Count__c, Restore_Failed_Count__c, Purged_Count__c, Error_Log__c
            FROM Archive_Job__c WHERE Id = :jobId
        ];
    }

    @AuraEnabled
    public static List<Archive_Job__c> getRecentJobs() {
        return [
            SELECT Id, Name, Object_Name__c, From_Date__c, To_Date__c, Record_Count__c, Estimated_MB__c,
                   Status__c, Backed_Up_Count__c, Archived_Count__c, Deleted_Count__c, Failed_Count__c,
                   Restored_Count__c
            FROM Archive_Job__c ORDER BY CreatedDate DESC LIMIT 20
        ];
    }

    // ---------- restore ----------

    /** Dry run for a whole job, based on a sample of its first archived records. */
    @AuraEnabled
    public static ArchiveRestoreService.Result restoreDryRunJob(Id jobId) {
        try {
            Archive_Job__c job = getRestorableJob(jobId);
            String apiName = ArchiveService.describe(job.Object_Name__c).getName();
            List<Archive_Record__b> rows = new List<Archive_Record__b>();
            for (Archive_Record__b r : ArchiveStore.instance.read(apiName,
                    ArchiveService.startOf(job.From_Date__c),
                    ArchiveService.endExclusive(job.To_Date__c).addSeconds(-1), DRY_RUN_SAMPLE)) {
                if (r.Job_Id__c == String.valueOf(jobId)) {
                    rows.add(r);
                }
            }
            return ArchiveRestoreService.process(apiName, rows, true);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    @AuraEnabled
    public static void startRestore(Id jobId) {
        try {
            Archive_Job__c job = getRestorableJob(jobId);
            if (job.From_Date__c.daysBetween(job.To_Date__c) > MAX_RESTORE_DAYS) {
                throw new ArchiveService.ArchiveException('Date range too large to restore in one job.');
            }
            ArchiveService.updateJob(jobId, new Map<String, Object>{ 'Status__c' => 'Restoring' });
            Database.executeBatch(
                new ArchiveRestoreBatch(job.Id, job.Object_Name__c, job.From_Date__c, job.To_Date__c), 1);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    // ---------- cleanup of restored archive rows ----------

    /** Dry run for a whole job, based on a sample of its first archived rows. Nothing is removed. */
    @AuraEnabled
    public static ArchiveCleanupService.Result cleanupDryRunJob(Id jobId, Integer days) {
        try {
            Integer d = cleanupDays(days);
            Archive_Job__c job = getCleanableJob(jobId);
            String apiName = ArchiveService.describe(job.Object_Name__c).getName();
            List<Archive_Record__b> rows = new List<Archive_Record__b>();
            for (Archive_Record__b r : ArchiveStore.instance.read(apiName,
                    ArchiveService.startOf(job.From_Date__c),
                    ArchiveService.endExclusive(job.To_Date__c).addSeconds(-1), DRY_RUN_SAMPLE)) {
                if (r.Job_Id__c == String.valueOf(jobId)) {
                    rows.add(r);
                }
            }
            return ArchiveCleanupService.process(apiName, rows, Datetime.now().addDays(-d), true);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    @AuraEnabled
    public static void startCleanup(Id jobId, Integer days) {
        try {
            Integer d = cleanupDays(days);
            Archive_Job__c job = getCleanableJob(jobId);
            if (job.From_Date__c.daysBetween(job.To_Date__c) > MAX_RESTORE_DAYS) {
                throw new ArchiveService.ArchiveException('Date range too large to clean up in one job.');
            }
            Long cutoffMs = Datetime.now().addDays(-d).getTime();
            ArchiveService.updateJob(jobId, new Map<String, Object>{ 'Status__c' => 'Cleaning Up' });
            Database.executeBatch(new ArchiveCleanupBatch(
                job.Id, job.Object_Name__c, job.From_Date__c, job.To_Date__c, cutoffMs, job.Status__c), 1);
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

    static Archive_Job__c getCleanableJob(Id jobId) {
        Archive_Job__c job = [
            SELECT Id, Object_Name__c, From_Date__c, To_Date__c, Status__c FROM Archive_Job__c WHERE Id = :jobId
        ];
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
            return ArchiveRestoreService.process(objectName, selectedRows(objectName, recordIds, fromDate, toDate), false);
        } catch (Exception e) {
            throw aura(e);
        }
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
                ArchiveService.endExclusive(toDate).addSeconds(-1), 2000)) {
            if (wanted.contains(r.Record_Id__c)) {
                rows.add(r);
            }
        }
        return rows;
    }

    static Archive_Job__c getRestorableJob(Id jobId) {
        Archive_Job__c job = [
            SELECT Id, Object_Name__c, From_Date__c, To_Date__c, Status__c FROM Archive_Job__c WHERE Id = :jobId
        ];
        if (!RESTORABLE_STATUSES.contains(job.Status__c)) {
            throw new ArchiveService.ArchiveException(
                'Only jobs in Archived, Deleted or Restored status can be restored (current: ' + job.Status__c + ').');
        }
        return job;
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
    public static List<ArchivedRow> searchArchive(String objectName, Date fromDate, Date toDate) {
        try {
            validateDates(fromDate, toDate);
            String apiName = ArchiveService.describe(objectName).getName();
            Datetime fromDt = ArchiveService.startOf(fromDate);
            Datetime toDt = ArchiveService.endExclusive(toDate).addSeconds(-1);
            List<ArchivedRow> rows = new List<ArchivedRow>();
            for (Archive_Record__b a : ArchiveStore.instance.read(apiName, fromDt, toDt, VIEWER_LIMIT)) {
                ArchivedRow r = new ArchivedRow();
                r.recordId = a.Record_Id__c;
                r.createdDate = a.Created_Date__c;
                r.json = a.Data__c;
                r.summary = summarize(a.Data__c);
                rows.add(r);
            }
            return rows;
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
