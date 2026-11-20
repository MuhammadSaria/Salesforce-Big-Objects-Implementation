/**
 * Cleans up a whole Archive Job: removes archive rows of records that were restored
 * (restored copy exists and is older than the cutoff). Rows that were not restored are kept.
 *
 * Same windowing as ArchiveRestoreBatch: one Big Object read per execute() (scope 1), and a
 * continuation window when a read returns a full page. Work items are Strings "startMillis|endMillis".
 */
public with sharing class ArchiveCleanupBatch implements Database.Batchable<String>, Database.Stateful {
    static final Integer PAGE = 1000;

    private Id jobId;
    private String objName;
    private Date fromD;
    private Date toD;
    private Long cutoffMs;
    private String previousStatus;
    private List<String> startItems; // null on the first batch => one item per day
    private ArchiveCleanupService.Result total;
    private List<String> pending = new List<String>();

    public ArchiveCleanupBatch(
        Id jobId, String objName, Date fromD, Date toD, Long cutoffMs, String previousStatus
    ) {
        this(jobId, objName, fromD, toD, cutoffMs, previousStatus, null, new ArchiveCleanupService.Result());
    }

    public ArchiveCleanupBatch(
        Id jobId, String objName, Date fromD, Date toD, Long cutoffMs, String previousStatus,
        List<String> startItems, ArchiveCleanupService.Result carry
    ) {
        this.jobId = jobId;
        this.objName = objName;
        this.fromD = fromD;
        this.toD = toD;
        this.cutoffMs = cutoffMs;
        this.previousStatus = previousStatus;
        this.startItems = startItems;
        this.total = carry;
    }

    public Iterable<String> start(Database.BatchableContext bc) {
        return startItems != null
            ? (Iterable<String>) new ArchiveRestoreBatch.ItemIterable(startItems)
            : (Iterable<String>) new ArchiveRestoreBatch.DayIterable(fromD, toD);
    }

    public void execute(Database.BatchableContext bc, List<String> items) {
        for (String item : items) { // scope is 1: one Big Object read per transaction
            try {
                cleanWindow(item);
            } catch (Exception e) {
                total.failed++;
                total.note('Window ' + item + ': ' + e.getMessage());
            }
        }
    }

    private void cleanWindow(String item) {
        List<String> parts = item.split('\\|');
        Long startMs = Long.valueOf(parts[0]);
        Long endMs = Long.valueOf(parts[1]);
        String apiName = ArchiveService.describe(objName).getName();

        // The ONLY Big Object read of this transaction.
        List<Archive_Record__b> raw = ArchiveStore.instance.read(
            apiName, Datetime.newInstance(startMs), Datetime.newInstance(endMs), PAGE);

        List<Archive_Record__b> mine = new List<Archive_Record__b>();
        for (Archive_Record__b r : raw) {
            if (r.Job_Id__c == String.valueOf(jobId)) {
                mine.add(r);
            }
        }

        // A full page means there may be more rows in this window. Rows that are kept (not restored)
        // stay in the Big Object, so the continuation starts from the last row read.
        if (raw.size() >= PAGE) {
            Long nextMs = raw[raw.size() - 1].Created_Date__c.getTime();
            if (nextMs > startMs) {
                pending.add(nextMs + '|' + endMs);
            } else {
                total.note('Window ' + item + ': more than ' + PAGE + ' archived records share one timestamp; some may not be cleaned');
            }
        }

        if (!mine.isEmpty()) {
            total.add(ArchiveCleanupService.process(apiName, mine, Datetime.newInstance(cutoffMs), false));
        }
    }

    public void finish(Database.BatchableContext bc) {
        if (!pending.isEmpty() && !Test.isRunningTest()) {
            Database.executeBatch(new ArchiveCleanupBatch(
                jobId, objName, fromD, toD, cutoffMs, previousStatus, pending, total), 1);
            return;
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
