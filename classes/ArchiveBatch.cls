/**
 * Stage 2: copies each record (as JSON) into the generic Big Object.
 * Nothing is deleted here. Deletion is a separate, user-approved stage.
 *
 * For every archived record it also writes one Archive_Link__b row per parent lookup
 * (e.g. Task.WhatId), so the archived record can later be found from its parent's page.
 */
public with sharing class ArchiveBatch implements Database.Batchable<SObject>, Database.Stateful {
    private Id jobId;
    private String objName;
    private Date fromD;
    private Date toD;

    private Integer archived = 0;
    private Integer failed = 0;
    private Integer linkFailed = 0;
    private String errorLog = '';

    public ArchiveBatch(Id jobId, String objName, Date fromD, Date toD) {
        this.jobId = jobId;
        this.objName = objName;
        this.fromD = fromD;
        this.toD = toD;
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        Datetime fromDt = ArchiveService.startOf(fromD);
        Datetime toDtExcl = ArchiveService.endExclusive(toD);
        String q = ArchiveService.selectClause(objName)
            + ' WHERE CreatedDate >= :fromDt AND CreatedDate < :toDtExcl ORDER BY CreatedDate, Id';
        return Database.getQueryLocator(q);
    }

    public void execute(Database.BatchableContext bc, List<SObject> scope) {
        List<Archive_Record__b> rows = new List<Archive_Record__b>();
        List<String> rowIds = new List<String>();
        Map<String, List<Archive_Link__b>> linksById = new Map<String, List<Archive_Link__b>>();
        String apiName = ArchiveService.describe(objName).getName();
        List<String> parentFields = ArchiveService.parentRefFields(objName);

        for (SObject r : scope) {
            String recId = String.valueOf(r.get('Id'));
            Map<String, Object> populated = r.getPopulatedFieldsAsMap();
            String json = JSON.serialize(populated);
            if (json.length() > ArchiveService.MAX_JSON_LENGTH) {
                failed++;
                errorLog = ArchiveService.appendLog(errorLog, recId + ': JSON exceeds 32000 chars, not archived');
                continue;
            }
            Datetime created = (Datetime) r.get('CreatedDate');
            rows.add(new Archive_Record__b(
                Object_Name__c = apiName,
                Created_Date__c = created,
                Record_Id__c = recId,
                Data__c = json,
                Job_Id__c = String.valueOf(jobId),
                Archived_On__c = System.now()
            ));
            rowIds.add(recId);
            linksById.put(recId, buildLinks(populated, parentFields, apiName, created, recId));
        }
        if (rows.isEmpty()) {
            return;
        }
        List<String> errs = ArchiveStore.instance.write(rows);
        List<Archive_Link__b> links = new List<Archive_Link__b>();
        for (Integer i = 0; i < rows.size(); i++) {
            if (errs[i] == null) {
                archived++;
                links.addAll(linksById.get(rowIds[i])); // only link records that really are archived
            } else {
                failed++;
                errorLog = ArchiveService.appendLog(errorLog, rowIds[i] + ': ' + errs[i]);
            }
        }
        if (!links.isEmpty()) {
            for (String e : ArchiveStore.instance.writeLinks(links)) {
                if (e != null) {
                    linkFailed++;
                }
            }
        }
    }

    private List<Archive_Link__b> buildLinks(
        Map<String, Object> populated, List<String> parentFields, String apiName, Datetime created, String recId
    ) {
        List<Archive_Link__b> out = new List<Archive_Link__b>();
        Set<String> seen = new Set<String>();
        String summary = ArchiveService.summaryOf(populated);
        for (String f : parentFields) {
            Object v = populated.get(f);
            if (v == null) {
                continue;
            }
            String parentId = String.valueOf(v);
            if (parentId.length() < 15 || !seen.add(parentId)) {
                continue;
            }
            out.add(new Archive_Link__b(
                Parent_Id__c = parentId,
                Object_Name__c = apiName,
                Created_Date__c = created,
                Record_Id__c = recId,
                Summary__c = summary,
                Job_Id__c = String.valueOf(jobId)
            ));
        }
        return out;
    }

    public void finish(Database.BatchableContext bc) {
        if (linkFailed > 0) {
            errorLog = ArchiveService.appendLog(errorLog, 'LINK: ' + linkFailed
                + ' parent-link row(s) could not be written. Those records ARE archived but will not show '
                + 'on their parent record page; use the Viewer to find them.');
        }
        Map<String, Object> vals = new Map<String, Object>{
            'Archived_Count__c' => archived,
            'Failed_Count__c' => failed,
            'Status__c' => archived > 0 || failed == 0 ? 'Archived' : 'Failed'
        };
        if (!String.isBlank(errorLog)) {
            vals.put('Error_Log__c', errorLog);
        }
        ArchiveService.updateJob(jobId, vals);
    }
}
