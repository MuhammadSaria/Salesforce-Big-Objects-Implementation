/**
 * Cleans up a whole Archive Job using cursor-based pagination over Archive_Record__b:
 * removes archive rows of records that were restored (restored copy exists and is older
 * than the cutoff). Rows that were not restored are kept.
 */
public with sharing class ArchiveCleanupBatch implements Database.Batchable<SObject>, Database.Stateful {
    static final Integer PAGE = 1000;

    private Id jobId;
    private String objName;
    private Date fromD;
    private Date toD;
    private Long cutoffMs;
    private String previousStatus;
    private Datetime afterCreatedDate;
    private String afterRecordId;
    private Integer rawPageSize = 0;
    private Datetime lastCreatedDate;
    private String lastRecordId;
    private ArchiveCleanupService.Result total;

    public ArchiveCleanupBatch(
        Id jobId, String objName, Date fromD, Date toD, Long cutoffMs, String previousStatus
    ) {
        this(jobId, objName, fromD, toD, cutoffMs, previousStatus, null, null, new ArchiveCleanupService.Result());
    }

    public ArchiveCleanupBatch(
        Id jobId, String objName, Date fromD, Date toD, Long cutoffMs, String previousStatus,
        Datetime afterCreatedDate, String afterRecordId, ArchiveCleanupService.Result carry
    ) {
        this.jobId = jobId;
        this.objName = objName;
        this.fromD = fromD;
        this.toD = toD;
        this.cutoffMs = cutoffMs;
        this.previousStatus = previousStatus;
        this.afterCreatedDate = afterCreatedDate;
        this.afterRecordId = afterRecordId;
        this.total = carry != null ? carry : new ArchiveCleanupService.Result();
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
            total.add(ArchiveCleanupService.process(apiName, rows, Datetime.newInstance(cutoffMs), false));
        } catch (Exception e) {
            total.failed += rows.size();
            total.note('Cleanup batch error: ' + e.getMessage());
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
                Database.executeBatch(new ArchiveCleanupBatch(
                    jobId, objName, fromD, toD, cutoffMs, previousStatus, lastCreatedDate, lastRecordId, total
                ), 200);
                return;
            }
            total.failed++;
            total.note('Cleanup batch cursor did not advance; aborting to prevent infinite loop.');
        }
        Archive_Job__c job = [SELECT Error_Log__c, Purged_Count__c FROM Archive_Job__c WHERE Id = :jobId];
        String log = job.Error_Log__c;
        log = ArchiveService.appendLog(log, 'CLEANUP: examined ' + total.total + ' archive row(s); removed '
            + total.purged + ' (and ' + total.linksPurged + ' parent link row(s)); kept ' + total.notRestored
            + ' not restored and ' + total.tooRecent + ' restored too recently; ' + total.failed + ' failed.');
        for (String m : total.messages) {
            log = ArchiveService.appendLog(log, 'CLEANUP: ' + m);
        }
        Decimal already = job.Purged_Count__c == null ? 0 : job.Purged_Count__c;
        ArchiveService.updateJob(jobId, new Map<String, Object>{
            'Purged_Count__c' => already + total.purged,
            'Status__c' => previousStatus,
            'Error_Log__c' => log
        });
    }
}
