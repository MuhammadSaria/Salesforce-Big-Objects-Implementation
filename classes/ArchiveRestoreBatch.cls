/**
 * Restores a whole Archive Job.
 *
 * IMPORTANT: Big Object queries are not allowed after DML in the same transaction, so every
 * execute() does exactly ONE Big Object read and then its DML. When a read returns a full page,
 * a continuation window (from the last Created_Date__c) is queued and picked up by a follow-up
 * batch started from finish().
 *
 * Work items are Strings "startMillis|endMillis".
 */
public with sharing class ArchiveRestoreBatch implements Database.Batchable<String>, Database.Stateful {
    static final Integer PAGE = 1000;

    private Id jobId;
    private String objName;
    private Date fromD;
    private Date toD;
    private List<String> startItems; // null on the first batch => build one item per day
    private ArchiveRestoreService.Result total;
    private List<String> pending = new List<String>();

    public ArchiveRestoreBatch(Id jobId, String objName, Date fromD, Date toD) {
        this(jobId, objName, fromD, toD, null, new ArchiveRestoreService.Result());
    }

    public ArchiveRestoreBatch(
        Id jobId, String objName, Date fromD, Date toD, List<String> startItems, ArchiveRestoreService.Result carry
    ) {
        this.jobId = jobId;
        this.objName = objName;
        this.fromD = fromD;
        this.toD = toD;
        this.startItems = startItems;
        this.total = carry;
    }

    public class ItemIterable implements Iterable<String> {
        List<String> items;
        public ItemIterable(List<String> items) {
            this.items = items;
        }
        public Iterator<String> iterator() {
            return items.iterator();
        }
    }

    public class DayIterable implements Iterable<String> {
        Date fromD;
        Date toD;
        public DayIterable(Date fromD, Date toD) {
            this.fromD = fromD;
            this.toD = toD;
        }
        public Iterator<String> iterator() {
            return new DayIterator(fromD, toD);
        }
    }

    public class DayIterator implements Iterator<String> {
        Date cur;
        Date last;
        public DayIterator(Date fromD, Date toD) {
            cur = fromD;
            last = toD;
        }
        public Boolean hasNext() {
            return cur <= last;
        }
        public String next() {
            Date d = cur;
            cur = cur.addDays(1);
            return ArchiveService.startOf(d).getTime() + '|' + (ArchiveService.endExclusive(d).getTime() - 1000);
        }
    }

    public Iterable<String> start(Database.BatchableContext bc) {
        return startItems != null ? (Iterable<String>) new ItemIterable(startItems) : (Iterable<String>) new DayIterable(fromD, toD);
    }

    public void execute(Database.BatchableContext bc, List<String> items) {
        for (String item : items) { // scope is 1: one Big Object read per transaction
            try {
                restoreWindow(item);
            } catch (Exception e) {
                total.failed++;
                total.note('Window ' + item + ': ' + e.getMessage());
            }
        }
    }

    private void restoreWindow(String item) {
        List<String> parts = item.split('\\|');
        Long startMs = Long.valueOf(parts[0]);
        Long endMs = Long.valueOf(parts[1]);
        String apiName = ArchiveService.describe(objName).getName();

        // The ONLY Big Object read of this transaction. It must come before any DML.
        List<Archive_Record__b> raw = ArchiveStore.instance.read(
            apiName, Datetime.newInstance(startMs), Datetime.newInstance(endMs), PAGE);

        List<Archive_Record__b> mine = new List<Archive_Record__b>();
        for (Archive_Record__b r : raw) {
            if (r.Job_Id__c == String.valueOf(jobId)) {
                mine.add(r);
            }
        }

        // Queue a continuation BEFORE DML (no Big Object access afterwards anyway).
        if (raw.size() >= PAGE) {
            Long nextMs = raw[raw.size() - 1].Created_Date__c.getTime();
            if (nextMs > startMs) {
                pending.add(nextMs + '|' + endMs);
            } else {
                total.note('Window ' + item + ': more than ' + PAGE + ' archived records share one timestamp; some may not be restored');
            }
        }

        if (!mine.isEmpty()) {
            total.add(ArchiveRestoreService.process(apiName, mine, false));
        }
    }

    public void finish(Database.BatchableContext bc) {
        if (!pending.isEmpty() && !Test.isRunningTest()) {
            Database.executeBatch(new ArchiveRestoreBatch(jobId, objName, fromD, toD, pending, total), 1);
            return;
        }
        Archive_Job__c job = [SELECT Error_Log__c FROM Archive_Job__c WHERE Id = :jobId];
        String log = job.Error_Log__c;
        for (String m : total.messages) {
            log = ArchiveService.appendLog(log, 'RESTORE: ' + m);
        }
        ArchiveService.updateJob(jobId, new Map<String, Object>{
            'Restored_Count__c' => total.restored,
            'Restore_Failed_Count__c' => total.failed,
            'Status__c' => 'Restored',
            'Error_Log__c' => log
        });
    }
}
