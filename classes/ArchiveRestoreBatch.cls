/**
 * Restores a whole Archive Job using cursor-based pagination over Archive_Record__b.
 *
 * Big Object rule: no Big Object read may follow DML in the same transaction.
 * start() performs the single Big Object read for this page (up to PAGE rows);
 * execute() only runs regular SOQL + DML + Queueable purge; finish() chains the
 * next cursor page if the raw page was full.
 */
public with sharing class ArchiveRestoreBatch implements Database.Batchable<SObject>, Database.Stateful {
    static final Integer PAGE = 1000;

    private Id jobId;
    private String objName;
    private Date fromD;
    private Date toD;
    private Datetime afterCreatedDate;
    private String afterRecordId;
    private Integer rawPageSize = 0;
    private Datetime lastCreatedDate;
    private String lastRecordId;
    private ArchiveRestoreService.Result total;
    private String previousStatus;

    public ArchiveRestoreBatch(Id jobId, String objName, Date fromD, Date toD) {
        this(jobId, objName, fromD, toD, 'Deleted');
    }

    public ArchiveRestoreBatch(Id jobId, String objName, Date fromD, Date toD, String previousStatus) {
        this(jobId, objName, fromD, toD, null, null, new ArchiveRestoreService.Result(), previousStatus);
    }

    public ArchiveRestoreBatch(
        Id jobId, String objName, Date fromD, Date toD,
        Datetime afterCreatedDate, String afterRecordId, ArchiveRestoreService.Result carry
    ) {
        this(jobId, objName, fromD, toD, afterCreatedDate, afterRecordId, carry, 'Deleted');
    }

    ArchiveRestoreBatch(
        Id jobId, String objName, Date fromD, Date toD,
        Datetime afterCreatedDate, String afterRecordId, ArchiveRestoreService.Result carry, String previousStatus
    ) {
        this.jobId = jobId;
        this.objName = objName;
        this.fromD = fromD;
        this.toD = toD;
        this.afterCreatedDate = afterCreatedDate;
        this.afterRecordId = afterRecordId;
        this.total = carry != null ? carry : new ArchiveRestoreService.Result();
        this.previousStatus = previousStatus;
    }

    public Iterable<SObject> start(Database.BatchableContext bc) {
        List<SObject> mine = new List<SObject>();
        if (fromD == null || toD == null) {
            rawPageSize = 0;
            return mine;
        }
        String apiName = ArchiveService.describe(objName).getName();
        Datetime fromDt = ArchiveService.startOf(fromD);
        Datetime toDt = ArchiveService.endInclusive(toD);

        List<Archive_Record__b> raw = afterCreatedDate == null
            ? ArchiveStore.instance.read(apiName, fromDt, toDt, PAGE)
            : ArchiveStore.instance.readAfter(apiName, afterCreatedDate, afterRecordId, toDt, PAGE);

        rawPageSize = raw.size();
        if (!raw.isEmpty()) {
            Archive_Record__b tail = raw[raw.size() - 1];
            lastCreatedDate = tail.Created_Date__c;
            lastRecordId = tail.Record_Id__c;
        }
        String jobStr = String.valueOf(jobId);
        for (Archive_Record__b r : raw) {
            if (r.Job_Id__c == jobStr) {
                mine.add(r);
            }
        }
        return mine;
    }

    public void execute(Database.BatchableContext bc, List<SObject> scope) {
        if (scope.isEmpty()) {
            return;
        }
        List<Archive_Record__b> rows = new List<Archive_Record__b>();
        for (SObject s : scope) {
            rows.add((Archive_Record__b) s);
        }
        try {
            String apiName = ArchiveService.describe(objName).getName();
            total.add(ArchiveRestoreService.process(apiName, rows, false));
        } catch (Exception e) {
            total.failed += rows.size();
            total.note('Restore batch error: ' + e.getMessage());
        }
    }

    public void finish(Database.BatchableContext bc) {
        String batchErr = ArchiveService.batchFailureSummary(bc == null ? null : bc.getJobId());
        if (!String.isBlank(batchErr)) {
            total.failed++;
            total.note(batchErr);
        }
        if (rawPageSize == PAGE && !Test.isRunningTest()) {
            Boolean canAdvance = lastCreatedDate != null
                && (lastCreatedDate != afterCreatedDate || lastRecordId != afterRecordId);
            if (canAdvance) {
                Database.executeBatch(new ArchiveRestoreBatch(
                    jobId, objName, fromD, toD, lastCreatedDate, lastRecordId, total, previousStatus
                ), 50);
                return;
            }
            total.failed++;
            total.note('Restore batch cursor did not advance; aborting to prevent infinite loop.');
        }
        Archive_Job__c job = [SELECT Error_Log__c, Restored_Count__c FROM Archive_Job__c WHERE Id = :jobId];
        String log = job.Error_Log__c;
        for (String m : total.messages) {
            log = ArchiveService.appendLog(log, 'RESTORE: ' + m);
        }
        Decimal prevRestored = job.Restored_Count__c == null ? 0 : job.Restored_Count__c;
        String finalStatus = (total.restored == 0 && total.alreadyRestored == 0 && total.failed > 0)
            ? (String.isBlank(previousStatus) ? 'Deleted' : previousStatus)
            : 'Restored';
        if (finalStatus == 'Restored' && !Test.isRunningTest()) {
            ArchiveService.updateJob(jobId, new Map<String, Object>{
                'Restored_Count__c' => prevRestored + total.restored,
                'Restore_Failed_Count__c' => total.failed,
                'Status__c' => 'Cleaning Manifest',
                'Error_Log__c' => log
            });
            // Remove any leftover selection manifest (e.g., if restored directly from Archived status).
            Database.executeBatch(new ArchiveSelectionCleanupBatch(jobId, null, 'Restored', ''), 200);
            return;
        }
        ArchiveService.updateJob(jobId, new Map<String, Object>{
            'Restored_Count__c' => prevRestored + total.restored,
            'Restore_Failed_Count__c' => total.failed,
            'Status__c' => finalStatus,
            'Error_Log__c' => log
        });
    }
}
