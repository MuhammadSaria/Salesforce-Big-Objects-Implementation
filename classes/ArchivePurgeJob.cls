/**
 * Removes archive rows (record rows + parent-link rows) for records that have been restored.
 *
 * Big Object rule: a Big Object write is not allowed after DML in the same transaction. A restore
 * does DML, so the purge runs here, in its own transaction, started with System.enqueueJob().
 */
public with sharing class ArchivePurgeJob implements Queueable {
    private List<Archive_Record__b> recordKeys; // index fields only
    private List<Archive_Link__b> linkKeys;     // index fields only

    public ArchivePurgeJob(List<Archive_Record__b> recordKeys, List<Archive_Link__b> linkKeys) {
        this.recordKeys = recordKeys;
        this.linkKeys = linkKeys;
    }

    /** Queues a purge of the given restored rows. Keeps only the index fields to stay small. */
    public static void enqueueFor(String objName, List<Archive_Record__b> restoredRows) {
        if (restoredRows == null || restoredRows.isEmpty()) {
            return;
        }
        List<Archive_Record__b> keys = new List<Archive_Record__b>();
        for (Archive_Record__b r : restoredRows) {
            keys.add(new Archive_Record__b(
                Object_Name__c = objName, Created_Date__c = r.Created_Date__c, Record_Id__c = r.Record_Id__c));
        }
        List<Archive_Link__b> links = ArchiveCleanupService.linkRows(objName, restoredRows);
        try {
            System.enqueueJob(new ArchivePurgeJob(keys, links));
        } catch (Exception e) {
            // Never fail a restore because the clean-up could not be queued.
            System.debug(LoggingLevel.WARN, 'Archive purge not queued: ' + e.getMessage());
        }
    }

    public void execute(QueueableContext ctx) {
        purge(recordKeys, linkKeys);
    }

    /** Links first: if the record row then fails to delete, it is still findable. */
    public static void purge(List<Archive_Record__b> recordKeys, List<Archive_Link__b> linkKeys) {
        if (linkKeys != null && !linkKeys.isEmpty()) {
            for (String err : ArchiveStore.instance.deleteLinks(linkKeys)) {
                if (err != null) {
                    System.debug(LoggingLevel.ERROR, 'Archive link purge error: ' + err);
                }
            }
        }
        if (recordKeys != null && !recordKeys.isEmpty()) {
            for (String err : ArchiveStore.instance.deleteRows(recordKeys)) {
                if (err != null) {
                    System.debug(LoggingLevel.ERROR, 'Archive record purge error: ' + err);
                }
            }
        }
    }
}
