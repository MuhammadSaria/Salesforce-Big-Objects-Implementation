@IsTest
private class ArchiveTest {
    /** In-memory replacement for the Big Object. */
    class MockStore extends ArchiveStore {
        public List<Archive_Record__b> rows = new List<Archive_Record__b>();
        public Boolean failWrites = false;
        public List<Archive_Selection__b> selections = new List<Archive_Selection__b>();
        public Boolean failSelectionWrites = false;
        public Boolean failSelectionDeletes = false;

        public override List<String> writeSelections(List<Archive_Selection__b> records) {
            List<String> errors = new List<String>();
            for (Archive_Selection__b record : records) {
                if (failSelectionWrites) {
                    errors.add('forced selection failure');
                    continue;
                }
                Boolean replaced = false;
                for (Integer i = 0; i < selections.size(); i++) {
                    if (selections[i].Job_Id__c == record.Job_Id__c
                        && selections[i].Record_Id__c == record.Record_Id__c) {
                        selections[i] = record;
                        replaced = true;
                        break;
                    }
                }
                if (!replaced) {
                    selections.add(record);
                }
                errors.add(null);
            }
            return errors;
        }

        public override List<Archive_Selection__b> readSelections(
            String jobId, String afterRecordId, Integer maxRows
        ) {
            Map<String, Archive_Selection__b> byId = new Map<String, Archive_Selection__b>();
            for (Archive_Selection__b selection : selections) {
                if (selection.Job_Id__c == jobId
                    && (String.isBlank(afterRecordId) || selection.Record_Id__c.compareTo(afterRecordId) > 0)) {
                    byId.put(selection.Record_Id__c, selection);
                }
            }
            List<String> ids = new List<String>(byId.keySet());
            ids.sort();
            List<Archive_Selection__b> page = new List<Archive_Selection__b>();
            for (String idValue : ids) {
                if (page.size() == maxRows) {
                    break;
                }
                page.add(byId.get(idValue));
            }
            return page;
        }

        public override List<String> deleteSelections(List<Archive_Selection__b> records) {
            List<String> errors = new List<String>();
            for (Archive_Selection__b record : records) {
                if (failSelectionDeletes) {
                    errors.add('forced selection cleanup failure');
                    continue;
                }
                for (Integer i = selections.size() - 1; i >= 0; i--) {
                    if (selections[i].Job_Id__c == record.Job_Id__c
                        && selections[i].Record_Id__c == record.Record_Id__c) {
                        selections.remove(i);
                    }
                }
                errors.add(null);
            }
            return errors;
        }

        public override List<String> write(List<Archive_Record__b> r) {
            List<String> errs = new List<String>();
            for (Archive_Record__b x : r) {
                if (failWrites) {
                    errs.add('forced failure');
                } else {
                    rows.add(x);
                    errs.add(null);
                }
            }
            return errs;
        }

        public override List<Archive_Record__b> read(String objName, Datetime fromDt, Datetime toDt, Integer maxRows) {
            List<Archive_Record__b> out = new List<Archive_Record__b>();
            for (Archive_Record__b x : rows) {
                if (x.Object_Name__c == objName && x.Created_Date__c >= fromDt && x.Created_Date__c <= toDt) {
                    out.add(x);
                }
            }
            return out;
        }

        public override List<Archive_Record__b> readAfter(
            String objName, Datetime afterDate, String afterRecordId, Datetime toDt, Integer maxRows
        ) {
            List<Archive_Record__b> out = new List<Archive_Record__b>();
            for (Archive_Record__b x : rows) {
                if (x.Object_Name__c != objName || x.Created_Date__c > toDt
                    || x.Created_Date__c < afterDate
                    || (x.Created_Date__c == afterDate && x.Record_Id__c.compareTo(afterRecordId) <= 0)) {
                    continue;
                }
                out.add(x);
                if (out.size() == maxRows) {
                    break;
                }
            }
            return out;
        }

        public override List<Archive_Record__b> readOne(String objName, Datetime createdDate, String recordId) {
            List<Archive_Record__b> out = new List<Archive_Record__b>();
            for (Archive_Record__b x : rows) {
                if (x.Object_Name__c == objName && x.Created_Date__c == createdDate && x.Record_Id__c == recordId) {
                    out.add(x);
                    break;
                }
            }
            return out;
        }

        public override List<Archive_Record__b> readByCreatedDates(
            String objName, Set<Datetime> createdDates, Integer maxRows
        ) {
            List<Archive_Record__b> out = new List<Archive_Record__b>();
            if (createdDates == null || createdDates.isEmpty()) {
                return out;
            }
            for (Archive_Record__b x : rows) {
                if (x.Object_Name__c == objName && createdDates.contains(x.Created_Date__c)) {
                    out.add(x);
                    if (out.size() >= maxRows) {
                        break;
                    }
                }
            }
            return out;
        }

        public List<Archive_Link__b> links = new List<Archive_Link__b>();
        public Boolean failLinkWrites = false;

        public override List<String> writeLinks(List<Archive_Link__b> r) {
            List<String> errs = new List<String>();
            for (Archive_Link__b x : r) {
                if (failLinkWrites) {
                    errs.add('forced link failure');
                } else {
                    links.add(x);
                    errs.add(null);
                }
            }
            return errs;
        }

        public override List<String> deleteRows(List<Archive_Record__b> r) {
            List<String> errs = new List<String>();
            for (Archive_Record__b x : r) {
                for (Integer i = rows.size() - 1; i >= 0; i--) {
                    if (rows[i].Object_Name__c == x.Object_Name__c && rows[i].Created_Date__c == x.Created_Date__c
                        && rows[i].Record_Id__c == x.Record_Id__c) {
                        rows.remove(i);
                    }
                }
                errs.add(null);
            }
            return errs;
        }

        public override List<String> deleteLinks(List<Archive_Link__b> r) {
            List<String> errs = new List<String>();
            for (Archive_Link__b x : r) {
                for (Integer i = links.size() - 1; i >= 0; i--) {
                    if (links[i].Parent_Id__c == x.Parent_Id__c && links[i].Object_Name__c == x.Object_Name__c
                        && links[i].Created_Date__c == x.Created_Date__c && links[i].Record_Id__c == x.Record_Id__c) {
                        links.remove(i);
                    }
                }
                errs.add(null);
            }
            return errs;
        }

        public override List<Archive_Link__b> readLinks(
            String parentId, String objName, Datetime fromDt, Datetime toDt, Integer maxRows
        ) {
            List<Archive_Link__b> out = new List<Archive_Link__b>();
            for (Archive_Link__b x : links) {
                if (x.Parent_Id__c != parentId) {
                    continue;
                }
                if (objName != null && x.Object_Name__c != objName) {
                    continue;
                }
                if (objName != null && fromDt != null && (x.Created_Date__c < fromDt || x.Created_Date__c > toDt)) {
                    continue;
                }
                out.add(x);
                if (out.size() >= maxRows) {
                    break;
                }
            }
            return out;
        }

        public override List<Archive_Link__b> readLinksAfter(
            String parentId, String objName, Datetime afterDate, String afterRecordId,
            Datetime fromDt, Datetime toDt, Integer maxRows
        ) {
            if (afterDate == null) {
                return readLinks(parentId, objName, fromDt, toDt, maxRows);
            }
            List<Archive_Link__b> out = new List<Archive_Link__b>();
            for (Archive_Link__b x : links) {
                if (x.Parent_Id__c != parentId || x.Object_Name__c != objName) {
                    continue;
                }
                if (fromDt != null && x.Created_Date__c < fromDt) {
                    continue;
                }
                if (toDt != null && x.Created_Date__c > toDt) {
                    continue;
                }
                if (x.Created_Date__c < afterDate
                    || (x.Created_Date__c == afterDate && x.Record_Id__c.compareTo(afterRecordId) <= 0)) {
                    continue;
                }
                out.add(x);
                if (out.size() >= maxRows) {
                    break;
                }
            }
            return out;
        }

        public override String nextLinkObject(String parentId, String afterObject) {
            List<String> names = new List<String>();
            for (Archive_Link__b x : links) {
                if (x.Parent_Id__c == parentId
                    && (afterObject == null || x.Object_Name__c.compareTo(afterObject) > 0)
                    && !names.contains(x.Object_Name__c)) {
                    names.add(x.Object_Name__c);
                }
            }
            names.sort();
            return names.isEmpty() ? null : names[0];
        }
    }

    static MockStore setup(Integer taskCount) {
        ArchiveService.allowedOverride = new Set<String>{ 'task', 'event' };
        MockStore ms = new MockStore();
        ArchiveStore.instance = ms;
        List<Task> tasks = new List<Task>();
        for (Integer i = 0; i < taskCount; i++) {
            tasks.add(new Task(Subject = 'Archive me ' + i, Description = 'a,b "c"'));
        }
        insert tasks;
        return ms;
    }

    static Date todayGmt() {
        return Datetime.now().dateGmt();
    }

    static Archive_Job__c newJob() {
        Date d = todayGmt();
        Archive_Job__c j = new Archive_Job__c(
            Object_Name__c = 'Task', From_Date__c = d, To_Date__c = d, Status__c = 'Backing Up');
        insert j;
        return j;
    }

    static void seedSelections(MockStore ms, Id jobId) {
        List<Archive_Selection__b> selections = new List<Archive_Selection__b>();
        for (SObject record : Database.query('SELECT Id FROM Task')) {
            selections.add(new Archive_Selection__b(
                Job_Id__c = String.valueOf(jobId),
                Record_Id__c = String.valueOf(record.get('Id'))
            ));
        }
        ms.writeSelections(selections);
    }

    @IsTest
    static void estimateAndOptions() {
        setup(5);
        ArchiveController.EstimateResult r = ArchiveController.getEstimate('Task', Date.today(), Date.today(), null);
        System.assertEquals(5, r.recordCount);
        System.assert(r.estimatedMb > 0);
        List<ArchiveController.Option> options = ArchiveController.getArchivableObjects();
        System.assertEquals(2, options.size());
        for (ArchiveController.Option option : options) {
            Schema.SObjectType objectType = Schema.getGlobalDescribe().get(option.value);
            System.assertEquals(objectType.getDescribe().getLabel(), option.label);
        }
    }

    @IsTest
    static void rejectsObjectsOutsideAllowList() {
        setup(1);
        try {
            ArchiveController.getEstimate('Account', Date.today(), Date.today(), null);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('not enabled'));
        }
    }

    @IsTest
    static void rejectsBadDates() {
        setup(1);
        try {
            ArchiveController.getEstimate('Task', Date.today(), Date.today().addDays(-1), null);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('From date'));
        }
    }

    // NOTE: Test.startTest() may only be called once per test method, and chaining from
    // finish() is skipped in tests, so each stage is verified in its own test.

    @IsTest
    static void stage1_backupCreatesCsvFile() {
        MockStore ms = setup(5);
        Archive_Job__c job = newJob();
        seedSelections(ms, job.Id);

        Test.startTest();
        Database.executeBatch(new ArchiveBackupBatch(job.Id, 'Task', Date.today(), Date.today()), 200);
        Test.stopTest();

        job = ArchiveController.getJob(job.Id);
        System.assertEquals('Backed Up', job.Status__c);
        System.assertEquals(5, job.Backed_Up_Count__c);
        System.assertEquals(1, ArchiveController.getBackupFiles(job.Id).size());
    }

    @IsTest
    static void startArchiveCapturesFilteredIdsOnce() {
        MockStore ms = setup(0);
        insert new List<Task>{
            new Task(Subject = 'Posted A', Status = 'Completed'),
            new Task(Subject = 'Open B', Status = 'Not Started'),
            new Task(Subject = 'Posted C', Status = 'Completed')
        };
        ArchiveFilterService.FilterConfig config = new ArchiveFilterService.FilterConfig();
        ArchiveFilterService.FilterCondition condition = new ArchiveFilterService.FilterCondition();
        condition.fieldName = 'Status';
        condition.operator = 'equals';
        condition.value = 'Completed';
        config.conditions.add(condition);

        Test.startTest();
        Id jobId = ArchiveController.startArchive(
            'Task', Date.today(), Date.today(), JSON.serialize(config)
        );
        Test.stopTest();

        Archive_Job__c job = ArchiveController.getJob(jobId);
        System.assertEquals('Backing Up', job.Status__c);
        System.assertEquals(2, job.Record_Count__c);
        System.assertEquals(2, ms.selections.size());
        Set<Id> selectedIds = new Set<Id>();
        for (Archive_Selection__b selection : ms.selections) {
            selectedIds.add((Id) selection.Record_Id__c);
        }
        Map<Id, Task> selectedRecords = new Map<Id, Task>([
            SELECT Id, Status FROM Task WHERE Id IN :selectedIds
        ]);
        for (Task selected : selectedRecords.values()) {
            System.assertEquals('Completed', selected.Status);
        }

        Task changed = selectedRecords.values()[0];
        changed.Status = 'Not Started';
        update changed;
        Task addedLater = new Task(Subject = 'Posted later', Status = 'Completed');
        insert addedLater;

        ArchiveBatch archive = new ArchiveBatch(jobId, 'Task', Date.today(), Date.today());
        List<SObject> manifestPage = new List<SObject>();
        for (SObject item : archive.start(null)) {
            manifestPage.add(item);
        }
        archive.execute(null, manifestPage);
        System.assertEquals(2, ms.rows.size(), 'archiving consumes the frozen IDs, not the filter again');
        Set<String> archivedIds = new Set<String>();
        for (Archive_Record__b row : ms.rows) {
            archivedIds.add(row.Record_Id__c);
        }
        System.assertEquals(new Set<String>{
            String.valueOf(selectedRecords.values()[0].Id),
            String.valueOf(selectedRecords.values()[1].Id)
        }, archivedIds);
        System.assert(!archivedIds.contains(String.valueOf(addedLater.Id)));
    }

    @IsTest
    static void filterValuesAreBoundAndUnsupportedOperatorsAreRejected() {
        setup(0);
        ArchiveService.allowedOverride.add('account');
        ArchiveFilterService.FilterConfig config = new ArchiveFilterService.FilterConfig();
        ArchiveFilterService.FilterCondition condition = new ArchiveFilterService.FilterCondition();
        condition.fieldName = 'Name';
        condition.operator = 'contains';
        condition.value = 'x\' OR Name != \'';
        config.conditions.add(condition);

        Map<String, Object> binds = new Map<String, Object>();
        String clause = ArchiveFilterService.buildWhereClause('Account', config, binds);
        System.assert(clause.contains('Name LIKE :fv1'));
        System.assertEquals('%' + condition.value + '%', binds.get('fv1'));
        System.assert(!clause.contains(condition.value));

        condition.operator = 'execute';
        try {
            ArchiveFilterService.buildWhereClause('Account', config, new Map<String, Object>());
            System.assert(false, 'unknown operators must be rejected');
        } catch (ArchiveService.ArchiveException e) {
            System.assert(e.getMessage().contains('not supported'));
        }
    }

    @IsTest
    static void filterMetadataLogicAndTypeValidation() {
        setup(0);
        ArchiveService.allowedOverride.add('account');
        List<ArchiveFilterService.FieldInfo> fields = ArchiveFilterService.getFilterableFields('Account');
        System.assert(fields.size() > 0);
        System.assert(fields[0].label != null);

        ArchiveFilterService.FilterConfig config = new ArchiveFilterService.FilterConfig();
        ArchiveFilterService.FilterCondition nameCondition = new ArchiveFilterService.FilterCondition();
        nameCondition.fieldName = 'Name';
        nameCondition.operator = 'startsWith';
        nameCondition.value = 'Alpha';
        config.conditions.add(nameCondition);
        ArchiveFilterService.FilterCondition revenueCondition = new ArchiveFilterService.FilterCondition();
        revenueCondition.fieldName = 'AnnualRevenue';
        revenueCondition.operator = 'greaterThan';
        revenueCondition.value = '100';
        config.conditions.add(revenueCondition);
        config.logic = '(1 AND 2)';

        Map<String, Object> binds = new Map<String, Object>();
        String clause = ArchiveFilterService.buildWhereClause('Account', config, binds);
        System.assert(clause.contains('Name LIKE :fv1 AND AnnualRevenue > :fv2'));
        System.assertEquals('Alpha%', binds.get('fv1'));
        System.assertEquals(Decimal.valueOf('100'), binds.get('fv2'));

        revenueCondition.operator = 'in';
        revenueCondition.value = '100,200';
        config.logic = 'AND';
        binds.clear();
        ArchiveFilterService.buildWhereClause('Account', config, binds);
        System.assertEquals(new List<Decimal>{ Decimal.valueOf('100'), Decimal.valueOf('200') }, binds.get('fv2'));

        revenueCondition.operator = 'contains';
        try {
            ArchiveFilterService.buildWhereClause('Account', config, new Map<String, Object>());
            System.assert(false, 'text matching must reject numeric fields');
        } catch (ArchiveService.ArchiveException e) {
            System.assert(e.getMessage().contains('Text matching is not supported'));
        }

        config.conditions.clear();
        System.assertEquals('', ArchiveFilterService.buildWhereClause('Account', config, new Map<String, Object>()));
        for (Integer i = 0; i < 21; i++) {
            config.conditions.add(nameCondition);
        }
        try {
            ArchiveFilterService.buildWhereClause('Account', config, new Map<String, Object>());
            System.assert(false, 'too many conditions must be rejected');
        } catch (ArchiveService.ArchiveException e) {
            System.assert(e.getMessage().contains('at most'));
        }
    }

    @IsTest
    static void selectionManifestCleanupIsBoundedAndReportsFailures() {
        MockStore ms = setup(0);
        Archive_Job__c job = newJob();
        List<Archive_Selection__b> selection = new List<Archive_Selection__b>{
            new Archive_Selection__b(Job_Id__c = String.valueOf(job.Id), Record_Id__c = '001000000000001AAA')
        };
        ms.writeSelections(selection);

        ArchiveSelectionCleanupBatch cleanup =
            new ArchiveSelectionCleanupBatch(job.Id, null, 'Archived', '');
        List<SObject> scope = new List<SObject>();
        for (SObject item : cleanup.start(null)) {
            scope.add(item);
        }
        cleanup.execute(null, scope);
        cleanup.finish(null);
        System.assertEquals(0, ms.selections.size());

        ms.writeSelections(selection);
        ms.failSelectionDeletes = true;
        cleanup = new ArchiveSelectionCleanupBatch(job.Id, null, 'Archived', '');
        scope.clear();
        for (SObject item : cleanup.start(null)) {
            scope.add(item);
        }
        cleanup.execute(null, scope);
        cleanup.finish(null);
        Archive_Job__c updated = ArchiveController.getJob(job.Id);
        System.assertEquals('Archived', updated.Status__c);
        System.assert(updated.Error_Log__c.contains('Manifest cleanup failed'));
        System.assertEquals(1, ms.selections.size());
    }

    @IsTest
    static void stage2_archiveCopiesToBigObjectAndViewerFindsIt() {
        MockStore ms = setup(5);
        Archive_Job__c job = newJob();
        seedSelections(ms, job.Id);

        Test.startTest();
        Database.executeBatch(new ArchiveBatch(job.Id, 'Task', Date.today(), Date.today()), 100);
        Test.stopTest();

        Archive_Job__c r = ArchiveController.getJob(job.Id);
        System.assertEquals('Archived', r.Status__c);
        System.assertEquals(5, r.Archived_Count__c);
        System.assertEquals(5, ms.rows.size());

        ArchiveController.ArchivePage found =
            ArchiveController.searchArchive('Task', Date.today(), Date.today(), null, null);
        System.assertEquals(5, found.rows.size());
        System.assertEquals(false, found.hasMore);
        System.assert(found.rows[0].summary.startsWith('Archive me'));
    }

    @IsTest
    static void archiveViewerPaginatesPast200RowsWithSameCreatedDate() {
        MockStore ms = setup(0);
        Date fromDate = Date.newInstance(2020, 1, 1);
        Date toDate = Date.newInstance(2020, 1, 1);
        Datetime created = Datetime.newInstance(2020, 1, 1, 12, 0, 0);
        for (Integer i = 0; i < 205; i++) {
            ms.rows.add(new Archive_Record__b(
                Object_Name__c = 'Task',
                Created_Date__c = created,
                Record_Id__c = String.valueOf(i).leftPad(18, '0'),
                Data__c = '{}'
            ));
        }

        ArchiveController.ArchivePage first =
            ArchiveController.searchArchive('Task', fromDate, toDate, null, null);
        System.assertEquals(200, first.rows.size());
        System.assertEquals(true, first.hasMore);

        ArchiveController.ArchivePage second = ArchiveController.searchArchive(
            'Task', fromDate, toDate, first.nextCreatedDate, first.nextRecordId
        );
        System.assertEquals(5, second.rows.size());
        System.assertEquals(false, second.hasMore);
        System.assertNotEquals(first.rows[199].recordId, second.rows[0].recordId);
    }

    @IsTest
    static void archiveStoreReadsAfterCursorWithoutMatchingRows() {
        Datetime afterDate = Datetime.newInstance(2000, 1, 1, 0, 0, 0);
        List<Archive_Record__b> rows = new ArchiveStore().readAfter(
            'ArchiveViewerPaginationTest', afterDate, '000000000000000000', afterDate.addDays(1), 1
        );
        System.assertEquals(0, rows.size());
    }

    @IsTest
    static void stage3_deleteRemovesOnlyVerifiedRecords() {
        MockStore ms = setup(5);
        Archive_Job__c job = newJob();
        // Seed the "archive" as if stage 2 had already run for these records.
        for (Task t : [SELECT Id, CreatedDate FROM Task]) {
            ms.rows.add(new Archive_Record__b(
                Object_Name__c = 'Task', Created_Date__c = t.CreatedDate, Record_Id__c = String.valueOf(t.Id),
                Job_Id__c = String.valueOf(job.Id), Data__c = '{}'));
        }
        job.Status__c = 'Archived';
        job.Archived_Count__c = 5;
        update job;

        Test.startTest();
        ArchiveController.startDelete(job.Id);
        Test.stopTest();

        Archive_Job__c r = ArchiveController.getJob(job.Id);
        System.assertEquals('Deleted', r.Status__c);
        System.assertEquals(5, r.Deleted_Count__c);
        System.assertEquals(0, [SELECT COUNT() FROM Task]);
    }

    @IsTest
    static void deleteSkipsRecordsNotInArchive() {
        MockStore ms = setup(3); // mock store rows stay empty => nothing verified
        Archive_Job__c job = newJob();
        seedSelections(ms, job.Id);

        Test.startTest();
        Database.executeBatch(new ArchiveDeleteBatch(job.Id, 'Task', Date.today(), Date.today()), 100);
        Test.stopTest();

        System.assertEquals(3, [SELECT COUNT() FROM Task], 'unverified records must NOT be deleted');
        Archive_Job__c updated = ArchiveController.getJob(job.Id);
        System.assertEquals(3, updated.Failed_Count__c);
        System.assertEquals('Archived', updated.Status__c, 'status must stay Archived when all deletes fail');
    }

    @IsTest
    static void deleteOnlyRemovesRecordsArchivedByThisJob() {
        MockStore ms = setup(2);
        Archive_Job__c job = newJob();
        Archive_Job__c otherJob = newJob();
        List<Task> tasks = [SELECT Id, CreatedDate FROM Task ORDER BY Id];
        ms.rows.add(new Archive_Record__b(
            Object_Name__c = 'Task',
            Created_Date__c = tasks[0].CreatedDate,
            Record_Id__c = String.valueOf(tasks[0].Id),
            Job_Id__c = String.valueOf(job.Id),
            Data__c = '{}'
        ));
        ms.rows.add(new Archive_Record__b(
            Object_Name__c = 'Task',
            Created_Date__c = tasks[1].CreatedDate,
            Record_Id__c = String.valueOf(tasks[1].Id),
            Job_Id__c = String.valueOf(otherJob.Id),
            Data__c = '{}'
        ));
        job.Status__c = 'Archived';
        job.Archived_Count__c = 1;
        otherJob.Status__c = 'Archived';
        update new List<Archive_Job__c>{ job, otherJob };

        Test.startTest();
        ArchiveController.startDelete(job.Id);
        Test.stopTest();

        System.assertEquals(0, [SELECT COUNT() FROM Task WHERE Id = :tasks[0].Id]);
        System.assertEquals(1, [SELECT COUNT() FROM Task WHERE Id = :tasks[1].Id]);
        System.assertEquals(1, ArchiveController.getJob(job.Id).Deleted_Count__c);
    }

    @IsTest
    static void failedWriteIsCountedAndNotDeletable() {
        MockStore ms = setup(2);
        ms.failWrites = true;
        Archive_Job__c job = newJob();
        seedSelections(ms, job.Id);

        Test.startTest();
        Database.executeBatch(new ArchiveBatch(job.Id, 'Task', Date.today(), Date.today()), 100);
        Test.stopTest();

        Archive_Job__c r = ArchiveController.getJob(job.Id);
        System.assertEquals('Failed', r.Status__c);
        System.assertEquals(2, r.Failed_Count__c);
        try {
            ArchiveController.startDelete(job.Id);
            System.assert(false, 'delete must be refused');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Archived status'));
        }
    }

    // ---------- restore ----------

    /** Copies every Task into the mock archive exactly like ArchiveBatch would. */
    static void seedArchive(MockStore ms, Id jobId) {
        for (Task t : [SELECT Id, Subject, Status, Priority, OwnerId, WhatId, ActivityDate, CreatedDate FROM Task]) {
            ms.rows.add(new Archive_Record__b(
                Object_Name__c = 'Task', Created_Date__c = t.CreatedDate, Record_Id__c = String.valueOf(t.Id),
                Job_Id__c = String.valueOf(jobId), Data__c = JSON.serialize(t.getPopulatedFieldsAsMap())));
        }
    }

    @IsTest
    static void restoreJobRecreatesDeletedRecords() {
        MockStore ms = setup(3);
        Archive_Job__c job = newJob();
        job.Status__c = 'Archived';
        update job;
        seedArchive(ms, job.Id);
        delete [SELECT Id FROM Task];

        Test.startTest();
        ArchiveController.startRestore(job.Id);
        Test.stopTest();

        System.assertEquals(3, [SELECT COUNT() FROM Task WHERE Legacy_Id__c != NULL]);
        Archive_Job__c r = ArchiveController.getJob(job.Id);
        System.assertEquals('Restored', r.Status__c);
        System.assertEquals(3, r.Restored_Count__c);
    }

    @IsTest
    static void restoreSkipsRecordsWhoseOriginalStillExists() {
        MockStore ms = setup(3);
        Archive_Job__c job = newJob();
        job.Status__c = 'Archived';
        update job;
        seedArchive(ms, job.Id); // originals NOT deleted

        ArchiveRestoreService.Result r = ArchiveController.restoreDryRunJob(job.Id);
        System.assertEquals(3, r.originalStillExists);
        System.assertEquals(0, r.restored);
    }

    @IsTest
    static void restoreSelectedClearsMissingParentAndIsIdempotent() {
        MockStore ms = setup(0);
        Account a = new Account(Name = 'Parent');
        insert a;
        insert new Task(Subject = 'Child', WhatId = a.Id);
        Archive_Job__c job = newJob();
        seedArchive(ms, job.Id);
        List<String> ids = new List<String>();
        for (Archive_Record__b b : ms.rows) {
            ids.add(b.Record_Id__c);
        }
        delete [SELECT Id FROM Task];
        delete a;

        ArchiveRestoreService.Result dry = ArchiveController.dryRunSelected('Task', ids, Date.today(), Date.today());
        System.assertEquals(1, dry.restored);
        System.assertEquals(1, dry.warnings);
        System.assertEquals(0, [SELECT COUNT() FROM Task], 'dry run must not write anything');

        ArchiveRestoreService.Result real = ArchiveController.restoreSelected('Task', ids, Date.today(), Date.today());
        System.assertEquals(1, real.restored);
        System.assertEquals(null, [SELECT WhatId FROM Task].WhatId);

        ArchiveRestoreService.Result again = ArchiveController.restoreSelected('Task', ids, Date.today(), Date.today());
        System.assertEquals(0, again.restored);
        System.assertEquals(1, again.originalStillExists + again.alreadyRestored);
        System.assertEquals(1, [SELECT COUNT() FROM Task], 'no duplicates');
    }

    @IsTest
    static void restoreRejectsBadInput() {
        setup(1);
        try {
            ArchiveController.dryRunSelected('Task', new List<String>(), Date.today(), Date.today());
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Select at least one'));
        }
        Archive_Job__c job = newJob(); // status Backing Up => not restorable
        try {
            ArchiveController.startRestore(job.Id);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('can be restored'));
        }
    }

    @IsTest
    static void restoreEventConvertsDatetimeIntegerBoolean() {
        MockStore ms = setup(0);
        Event ev = new Event(Subject = 'Meeting', StartDateTime = Datetime.now(), DurationInMinutes = 30, IsAllDayEvent = false);
        insert ev;
        Event q = [SELECT Id, Subject, StartDateTime, DurationInMinutes, IsAllDayEvent, CreatedDate FROM Event];
        ms.rows.add(new Archive_Record__b(
            Object_Name__c = 'Event', Created_Date__c = q.CreatedDate, Record_Id__c = String.valueOf(q.Id),
            Data__c = JSON.serialize(q.getPopulatedFieldsAsMap())));
        delete q;

        ArchiveRestoreService.Result r = ArchiveController.restoreSelected(
            'Event', new List<String>{ String.valueOf(q.Id) }, Date.today(), Date.today());
        System.assertEquals(1, r.restored, String.join(r.messages, '; '));
        Event back = [SELECT DurationInMinutes, IsAllDayEvent FROM Event];
        System.assertEquals(30, back.DurationInMinutes);
        System.assertEquals(false, back.IsAllDayEvent);
    }

    @IsTest
    static void convertHandlesAllTypes() {
        System.assertEquals(Date.newInstance(2024, 1, 15), ArchiveRestoreService.convert(Schema.DisplayType.DATE, '2024-01-15'));
        System.assertEquals(Time.newInstance(10, 30, 5, 0), ArchiveRestoreService.convert(Schema.DisplayType.TIME, '10:30:05.000Z'));
        System.assertEquals(7, ArchiveRestoreService.convert(Schema.DisplayType.INTEGER, 7.0));
        System.assertEquals(7L, ArchiveRestoreService.convert(Schema.DisplayType.LONG, '7'));
        System.assertEquals(1.5, ArchiveRestoreService.convert(Schema.DisplayType.CURRENCY, 1.5));
        System.assertEquals(true, ArchiveRestoreService.convert(Schema.DisplayType.BOOLEAN, 'true'));
        System.assertEquals('x', ArchiveRestoreService.convert(Schema.DisplayType.STRING, 'x'));
    }

    @IsTest
    static void realStoreReadAndEmptyWrite() {
        // Exercises the real ArchiveStore without persisting anything
        // (Big Object writes are never rolled back, so we write an empty list).
        ArchiveStore real = new ArchiveStore();
        System.assertEquals(0, real.write(new List<Archive_Record__b>()).size());
        System.assertEquals(0, real.writeSelections(new List<Archive_Selection__b>()).size());
        System.assertEquals(0, real.readSelections('a00000000000001AAA', null, 10).size());
        System.assertEquals(0, real.readSelections('a00000000000001AAA', '001000000000001AAA', 10).size());
        System.assertEquals(0, real.deleteSelections(new List<Archive_Selection__b>()).size());
        System.assertEquals(0, real.read('Task', Datetime.now().addYears(-50), Datetime.now().addYears(-49), 10).size());
        System.assertEquals(0, real.readOne('Task', Datetime.now().addYears(-50), '001000000000001AAA').size());
        System.assertEquals(0, real.readByCreatedDates('Task', new Set<Datetime>{ Datetime.now().addYears(-50) }, 10).size());
        System.assertEquals(0, real.writeLinks(new List<Archive_Link__b>()).size());
        String pid = '001000000000000AAA';
        System.assertEquals(0, real.readLinks(pid, null, null, null, 10).size());
        System.assertEquals(0, real.readLinks(pid, 'Task', null, null, 10).size());
        System.assertEquals(0, real.readLinks(pid, 'Task', Datetime.now().addYears(-50), Datetime.now().addYears(-49), 10).size());
        Datetime cursorDate = Datetime.now().addYears(-50);
        System.assertEquals(0, real.readLinksAfter(pid, 'Task', cursorDate, '001000000000001AAA',
            null, null, 10).size());
        System.assertEquals(0, real.readLinksAfter(pid, 'Task', cursorDate, '001000000000001AAA',
            cursorDate, cursorDate.addDays(1), 10).size());
        System.assertEquals(null, real.nextLinkObject(pid, null));
        System.assertEquals(null, real.nextLinkObject(pid, 'Task'));
    }

    // ---------- parent links and the "Archived Related Records" component ----------

    /** Archives two Tasks of one Account (stage 2) and returns the account. */
    static Account archiveChildrenOfAccount(MockStore ms) {
        Account a = new Account(Name = 'Parent Co');
        insert a;
        insert new List<Task>{
            new Task(Subject = 'Child one', WhatId = a.Id),
            new Task(Subject = 'Child two', WhatId = a.Id)
        };
        Archive_Job__c job = newJob();
        seedSelections(ms, job.Id);
        Test.startTest();
        Database.executeBatch(new ArchiveBatch(job.Id, 'Task', Date.today(), Date.today()), 100);
        Test.stopTest();
        return a;
    }

    @IsTest
    static void stage2_writesOneParentLinkPerRecord() {
        MockStore ms = setup(0);
        Account a = archiveChildrenOfAccount(ms);
        System.assertEquals(2, ms.rows.size());
        System.assertEquals(2, ms.links.size(), 'WhatId and the auto-filled AccountId point to the same parent: one link each');
        System.assertEquals(String.valueOf(a.Id), ms.links[0].Parent_Id__c);
        System.assert(ms.links[0].Summary__c.startsWith('Child'));
    }

    @IsTest
    static void relatedObjectOptionsOnlyIncludeObjectsLinkedToParent() {
        MockStore ms = setup(0);
        Account a = archiveChildrenOfAccount(ms);
        List<ArchiveRelatedController.RelatedObjectOption> options =
            ArchiveRelatedController.getRelatedObjectOptions(a.Id);
        System.assertEquals(1, options.size());
        System.assertEquals('Task', options[0].value);
        Schema.SObjectType taskType = Schema.getGlobalDescribe().get('Task');
        System.assertEquals(taskType.getDescribe().getLabel(), options[0].label);

        Account withoutArchive = new Account(Name = 'No archived children');
        insert withoutArchive;
        System.assertEquals(0, ArchiveRelatedController.getRelatedObjectOptions(withoutArchive.Id).size());
    }

    @IsTest
    static void failedLinkWriteIsLoggedButRecordStaysArchived() {
        MockStore ms = setup(0);
        ms.failLinkWrites = true;
        Account a = new Account(Name = 'Parent Co');
        insert a;
        insert new Task(Subject = 'Child', WhatId = a.Id);
        Archive_Job__c job = newJob();
        seedSelections(ms, job.Id);
        Test.startTest();
        Database.executeBatch(new ArchiveBatch(job.Id, 'Task', Date.today(), Date.today()), 100);
        Test.stopTest();
        Archive_Job__c r = ArchiveController.getJob(job.Id);
        System.assertEquals('Archived', r.Status__c);
        System.assertEquals(1, r.Archived_Count__c);
        System.assert(r.Error_Log__c.contains('LINK:'));
    }

    @IsTest
    static void relatedSearchFiltersAndRestoreWorks() {
        MockStore ms = setup(0);
        Account a = archiveChildrenOfAccount(ms);
        delete [SELECT Id FROM Task]; // the children are now "deleted"

        List<ArchiveRelatedController.RelatedRow> all =
            ArchiveRelatedController.searchRelated(a.Id, null, null, null, null, null).rows;
        System.assertEquals(2, all.size());
        System.assertEquals('Archived', all[0].status);

        System.assertEquals(2, ArchiveRelatedController.searchRelated(a.Id, 'Task', Date.today(), Date.today(), null, null).rows.size());
        System.assertEquals(2, ArchiveRelatedController.searchRelated(a.Id, null, Date.today(), Date.today(), null, null).rows.size());
        System.assertEquals(0, ArchiveRelatedController.searchRelated(a.Id, null, Date.today().addDays(-5), Date.today().addDays(-4), null, null).rows.size());
        System.assertEquals(1, ArchiveRelatedController.searchRelated(a.Id, null, null, null, 'ONE', null).rows.size());
        System.assertEquals(0, ArchiveRelatedController.searchRelated(a.Id, null, null, null, 'zzz', null).rows.size());

        List<String> keys = new List<String>{ all[0].key };
        ArchiveRestoreService.Result dry = ArchiveRelatedController.dryRunRestore(keys);
        System.assertEquals(1, dry.restored);
        System.assertEquals(0, [SELECT COUNT() FROM Task], 'dry run must not write');

        ArchiveRestoreService.Result real = ArchiveRelatedController.restoreRelated(keys);
        System.assertEquals(1, real.restored, String.join(real.messages, '; '));
        System.assertEquals(1, [SELECT COUNT() FROM Task WHERE WhatId = :a.Id], 'back under its parent');

        System.assertEquals(1, [SELECT COUNT() FROM AsyncApexJob WHERE ApexClass.Name = 'ArchivePurgeJob'],
            'a purge of the restored record was queued');
        // Run what the queued job does (a queueable cannot run here: Test.startTest was already used).
        ArchivePurgeJob.purge(
            new List<Archive_Record__b>{ new Archive_Record__b(Object_Name__c = 'Task',
                Created_Date__c = all[0].createdDate, Record_Id__c = all[0].recordId) },
            new List<Archive_Link__b>{ new Archive_Link__b(Parent_Id__c = String.valueOf(a.Id),
                Object_Name__c = 'Task', Created_Date__c = all[0].createdDate, Record_Id__c = all[0].recordId) });
        System.assertEquals(1, ms.rows.size(), 'the restored record left the archive');
        System.assertEquals(1, ms.links.size(), 'and so did its link row');
        List<ArchiveRelatedController.RelatedRow> left =
            ArchiveRelatedController.searchRelated(a.Id, null, null, null, null, null).rows;
        System.assertEquals(1, left.size());
        System.assertEquals(all[1].key, left[0].key);
    }

    @IsTest
    static void relatedListSummaryIncludesOpportunityCloseDate() {
        MockStore ms = setup(0);
        ArchiveService.allowedOverride.add('opportunity');
        Account a = new Account(Name = 'Opportunity parent');
        insert a;
        Opportunity opp = new Opportunity(
            Name = 'Annual Support', AccountId = a.Id, StageName = 'Prospecting',
            CloseDate = Date.newInstance(2026, 11, 25));
        insert opp;

        Datetime createdDate = Datetime.newInstance(2020, 1, 1, 0, 0, 0);
        ms.rows.add(new Archive_Record__b(
            Object_Name__c = 'Opportunity', Created_Date__c = createdDate, Record_Id__c = String.valueOf(opp.Id),
            Data__c = JSON.serialize(new Map<String, Object>{
                'Name' => opp.Name, 'CloseDate' => opp.CloseDate
            })));
        ms.links.add(new Archive_Link__b(
            Parent_Id__c = String.valueOf(a.Id), Object_Name__c = 'Opportunity',
            Created_Date__c = createdDate, Record_Id__c = String.valueOf(opp.Id), Summary__c = opp.Name));
        delete opp;

        ArchiveRelatedController.RelatedPage page =
            ArchiveRelatedController.searchRelated(a.Id, 'Opportunity', null, null, null, null);
        System.assertEquals(1, page.rows.size());
        System.assertEquals('Annual Support | Close Date: 2026-11-25', page.rows[0].summary);
    }

    @IsTest
    static void relatedSearchPaginatesAcrossBigObjectIndex() {
        MockStore ms = setup(0);
        Account a = new Account(Name = 'Page parent');
        insert a;
        List<Task> tasks = new List<Task>();
        for (Integer i = 0; i < 7; i++) {
            tasks.add(new Task(Subject = 'Page ' + i, WhatId = a.Id));
        }
        insert tasks;
        Datetime firstDate = Datetime.newInstance(2020, 1, 1, 0, 0, 0);
        List<String> taskIds = new List<String>();
        for (Task t : tasks) {
            taskIds.add(String.valueOf(t.Id));
        }
        taskIds.sort();
        for (String taskId : taskIds) {
            ms.links.add(new Archive_Link__b(
                Parent_Id__c = String.valueOf(a.Id), Object_Name__c = 'Task',
                Created_Date__c = firstDate, Record_Id__c = taskId));
        }
        delete tasks;

        ArchiveRelatedController.RelatedPage first =
            ArchiveRelatedController.searchRelated(a.Id, null, null, null, null, null);
        System.assertEquals(5, first.rows.size());
        System.assert(first.hasMore);
        System.assertNotEquals(null, first.nextCursor);

        ArchiveRelatedController.RelatedPage second =
            ArchiveRelatedController.searchRelated(a.Id, null, null, null, null, first.nextCursor);
        System.assertEquals(2, second.rows.size());
        System.assertEquals(false, second.hasMore);
        Set<String> keys = new Set<String>();
        for (ArchiveRelatedController.RelatedRow row : first.rows) {
            keys.add(row.key);
        }
        for (ArchiveRelatedController.RelatedRow row : second.rows) {
            System.assert(!keys.contains(row.key), 'pages must not repeat records');
        }
    }

    @IsTest
    static void relatedSearchHidesAndPurgesRecordsRestoredEarlier() {
        MockStore ms = setup(0);
        Account a = archiveChildrenOfAccount(ms);
        String firstId = ms.rows[0].Record_Id__c; // restored by some other route; the other still exists
        delete [SELECT Id FROM Task WHERE Id = :firstId];
        insert new Task(Subject = 'back', WhatId = a.Id, Legacy_Id__c = firstId);

        List<ArchiveRelatedController.RelatedRow> shown =
            ArchiveRelatedController.searchRelated(a.Id, null, null, null, null, null).rows;
        System.assertEquals(0, shown.size(), 'existing / restored records are not listed');
        System.assertEquals(1, ms.rows.size(), 'the restored one was removed from the archive');
    }

    @IsTest
    static void purgeJobRemovesRowsAndLinks() {
        MockStore ms = setup(0);
        Account a = archiveChildrenOfAccount(ms);
        List<Archive_Record__b> restored = new List<Archive_Record__b>{ ms.rows[0] };
        Archive_Link__b l = ms.links[0];
        new ArchivePurgeJob(
            new List<Archive_Record__b>{ new Archive_Record__b(Object_Name__c = 'Task',
                Created_Date__c = restored[0].Created_Date__c, Record_Id__c = restored[0].Record_Id__c) },
            new List<Archive_Link__b>{ new Archive_Link__b(Parent_Id__c = l.Parent_Id__c, Object_Name__c = 'Task',
                Created_Date__c = l.Created_Date__c, Record_Id__c = l.Record_Id__c) }
        ).execute(null);
        ArchivePurgeJob.enqueueFor('Task', restored); // queues without error
        System.assertEquals(1, ms.rows.size());
        System.assertEquals(1, ms.links.size());
        ArchivePurgeJob.enqueueFor('Task', new List<Archive_Record__b>()); // nothing to do
    }

    @IsTest
    static void relatedRejectsBadInput() {
        setup(0);
        Account a = new Account(Name = 'P');
        insert a;
        try {
            ArchiveRelatedController.searchRelated(null, null, null, null, null, null);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('No parent'));
        }
        try {
            ArchiveRelatedController.searchRelated(a.Id, null, Date.today(), null, null, null);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('both From and To'));
        }
        try {
            ArchiveRelatedController.searchRelated(a.Id, 'Account', null, null, null, null);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('not enabled'));
        }
        try {
            ArchiveRelatedController.dryRunRestore(new List<String>());
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Select at least one'));
        }
        List<String> tooMany = new List<String>();
        for (Integer i = 0; i < 51; i++) {
            tooMany.add('Task|0|' + i);
        }
        try {
            ArchiveRelatedController.restoreRelated(tooMany);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('at most'));
        }
        ArchiveRestoreService.Result missing = ArchiveRelatedController.dryRunRestore(
            new List<String>{ 'Task|' + Datetime.now().getTime() + '|00T000000000000AAA' });
        System.assertEquals(1, missing.failed);
    }

    // ---------- cleanup of restored archive rows ----------

    static List<String> seedArchiveWithLinks(MockStore ms, Id jobId, Account parent) {
        seedArchive(ms, jobId);
        List<String> ids = new List<String>();
        for (Archive_Record__b b : ms.rows) {
            ids.add(b.Record_Id__c);
            ms.links.add(new Archive_Link__b(
                Parent_Id__c = String.valueOf(parent.Id), Object_Name__c = 'Task',
                Created_Date__c = b.Created_Date__c, Record_Id__c = b.Record_Id__c));
        }
        return ids;
    }

    @IsTest
    static void cleanupRemovesOnlyOldRestoredRowsAndTheirLinks() {
        MockStore ms = setup(0);
        Account a = new Account(Name = 'Parent');
        insert a;
        insert new List<Task>{ new Task(Subject = 'One', WhatId = a.Id), new Task(Subject = 'Two', WhatId = a.Id) };
        Archive_Job__c job = newJob();
        List<String> ids = seedArchiveWithLinks(ms, job.Id, a);
        delete [SELECT Id FROM Task];

        // Restore only the first record, then make that restored copy look 40 days old.
        insert new Task(Subject = 'One', WhatId = a.Id, Legacy_Id__c = ids[0]); // restored earlier
        Test.setCreatedDate([SELECT Id FROM Task WHERE Legacy_Id__c = :ids[0]].Id, Datetime.now().addDays(-40));
        job.Status__c = 'Restored';
        update job;

        ArchiveCleanupService.Result dry = ArchiveController.cleanupDryRunJob(job.Id, 30);
        System.assertEquals(2, dry.total);
        System.assertEquals(1, dry.purged);
        System.assertEquals(1, dry.notRestored);
        System.assertEquals(2, ms.rows.size(), 'dry run must not remove anything');

        Test.startTest();
        ArchiveController.startCleanup(job.Id, 30);
        Test.stopTest();

        System.assertEquals(1, ms.rows.size());
        System.assertEquals(ids[1], ms.rows[0].Record_Id__c, 'the record that was NOT restored must be kept');
        System.assertEquals(1, ms.links.size());
        System.assertEquals(ids[1], ms.links[0].Record_Id__c);
        Archive_Job__c r = ArchiveController.getJob(job.Id);
        System.assertEquals('Restored', r.Status__c, 'status goes back to what it was');
        System.assertEquals(1, r.Purged_Count__c);
        System.assert(r.Error_Log__c.contains('CLEANUP:'));
        System.assertEquals(1, [SELECT COUNT() FROM Task], 'the restored record in Salesforce is untouched');
    }

    @IsTest
    static void cleanupKeepsRecentlyRestoredAndUnrestoredRows() {
        MockStore ms = setup(0);
        Account a = new Account(Name = 'Parent');
        insert a;
        insert new List<Task>{ new Task(Subject = 'One', WhatId = a.Id), new Task(Subject = 'Two', WhatId = a.Id) };
        Archive_Job__c job = newJob();
        List<String> ids = seedArchiveWithLinks(ms, job.Id, a);
        delete [SELECT Id FROM Task];
        insert new Task(Subject = 'One', WhatId = a.Id, Legacy_Id__c = ids[0]); // just restored
        job.Status__c = 'Deleted';
        update job;

        ArchiveCleanupService.Result dry = ArchiveController.cleanupDryRunJob(job.Id, 30);
        System.assertEquals(0, dry.purged);
        System.assertEquals(1, dry.tooRecent);
        System.assertEquals(1, dry.notRestored);

        Test.startTest();
        ArchiveController.startCleanup(job.Id, 30);
        Test.stopTest();

        System.assertEquals(2, ms.rows.size(), 'nothing may be removed');
        System.assertEquals(2, ms.links.size());
        System.assertEquals('Deleted', ArchiveController.getJob(job.Id).Status__c);
    }

    @IsTest
    static void cleanupKeepsArchiveWhenRestoredCopyWasDeletedAgain() {
        MockStore ms = setup(0);
        Archive_Job__c job = newJob();
        insert new Task(Subject = 'One');
        seedArchive(ms, job.Id);
        String id = ms.rows[0].Record_Id__c;
        delete [SELECT Id FROM Task];
        insert new Task(Subject = 'One', Legacy_Id__c = id); // restored earlier
        delete [SELECT Id FROM Task]; // restored copy deleted again: the archive is the only copy
        job.Status__c = 'Restored';
        update job;

        ArchiveCleanupService.Result dry = ArchiveController.cleanupDryRunJob(job.Id, 1);
        System.assertEquals(0, dry.purged);
        System.assertEquals(1, dry.notRestored);
    }

    @IsTest
    static void cleanupRejectsBadInput() {
        setup(0);
        Archive_Job__c job = newJob(); // status Backing Up
        try {
            ArchiveController.cleanupDryRunJob(job.Id, 30);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Deleted or Restored'));
        }
        job.Status__c = 'Restored';
        update job;
        try {
            ArchiveController.startCleanup(job.Id, 0);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('between 1 and'));
        }
        try {
            ArchiveController.cleanupDryRunJob(job.Id, 5000);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('between 1 and'));
        }
        System.assertEquals('Restored', ArchiveController.getJob(job.Id).Status__c, 'a refused request changes nothing');
    }

    @IsTest
    static void realStoreDeleteWithEmptyList() {
        ArchiveStore real = new ArchiveStore();
        System.assertEquals(0, real.deleteRows(new List<Archive_Record__b>()).size());
        System.assertEquals(0, real.deleteLinks(new List<Archive_Link__b>()).size());
        // Note: deleting a row that does not exist makes the platform throw an uncatchable
        // "Internal Salesforce.com Query Error" in tests, so only empty lists are used here.
    }

    @IsTest
    static void summarizeFallsBack() {
        System.assertEquals('', ArchiveController.summarize(null));
        System.assertEquals('x', ArchiveController.summarize('{"Name":"x"}'));
        System.assertEquals('not json', ArchiveController.summarize('not json'));
    }

    @IsTest
    static void archiveSummaryIncludesObjectSpecificDates() {
        Date targetDate = Date.newInstance(2026, 11, 25);
        System.assertEquals('Annual Support | Close Date: 2026-11-25',
            ArchiveService.summaryOf('Opportunity', new Map<String, Object>{
                'Name' => 'Annual Support', 'CloseDate' => targetDate
            }));
        System.assertEquals('Saria Irfan | Date Established: 2026-11-25',
            ArchiveService.summaryOf('npe03__Recurring_Donation__c', new Map<String, Object>{
                'Name' => 'Saria Irfan', 'npe03__Date_Established__c' => targetDate
            }));
        System.assertEquals('Child task', ArchiveService.summaryOf('Task', new Map<String, Object>{
            'Subject' => 'Child task'
        }));
    }

    @IsTest
    static void filterExecutesRealOrInCustomLogicAndOptionalDates() {
        MockStore ms = setup(0);
        ArchiveService.allowedOverride.add('account');
        insert new List<Account>{
            new Account(Name = 'UK One', BillingCity = 'United Kingdom', AnnualRevenue = 500),
            new Account(Name = 'United Two', BillingCity = 'United', AnnualRevenue = 200),
            new Account(Name = 'France Three', BillingCity = 'France', AnnualRevenue = 500)
        };

        // 1. IN with typed List<String> and optional (null) dates + preview rows
        ArchiveFilterService.FilterConfig inCfg = new ArchiveFilterService.FilterConfig();
        ArchiveFilterService.FilterCondition inCond = new ArchiveFilterService.FilterCondition();
        inCond.fieldName = 'BillingCity';
        inCond.operator = 'in';
        inCond.value = 'United, United Kingdom';
        inCfg.conditions.add(inCond);

        ArchiveController.EstimateResult inEst =
            ArchiveController.getEstimate('Account', null, null, JSON.serialize(inCfg));
        System.assertEquals(2, inEst.recordCount);
        System.assertEquals(2, inEst.previewRows.size());

        // 2. OR logic
        ArchiveFilterService.FilterConfig orCfg = new ArchiveFilterService.FilterConfig();
        orCfg.logic = 'OR';
        ArchiveFilterService.FilterCondition c1 = new ArchiveFilterService.FilterCondition();
        c1.fieldName = 'BillingCity'; c1.operator = 'equals'; c1.value = 'United';
        ArchiveFilterService.FilterCondition c2 = new ArchiveFilterService.FilterCondition();
        c2.fieldName = 'BillingCity'; c2.operator = 'equals'; c2.value = 'United Kingdom';
        orCfg.conditions.add(c1);
        orCfg.conditions.add(c2);
        System.assertEquals(2, ArchiveController.getEstimate('Account', null, null, JSON.serialize(orCfg)).recordCount);

        // 3. Custom logic: (1 OR 2) AND 3 (with Decimal IN) + NOT
        ArchiveFilterService.FilterCondition c3 = new ArchiveFilterService.FilterCondition();
        c3.fieldName = 'AnnualRevenue'; c3.operator = 'in'; c3.value = '500, 999';
        orCfg.conditions.add(c3);
        orCfg.logic = '(1 OR 2) AND 3';
        System.assertEquals(1, ArchiveController.getEstimate('Account', null, null, JSON.serialize(orCfg)).recordCount);

        // Custom logic must reference every defined condition
        orCfg.logic = 'NOT (1 OR 2)';
        Boolean missingRefRejected = false;
        try {
            ArchiveFilterService.buildConditionExpression('Account', orCfg, new Map<String, Object>());
        } catch (ArchiveService.ArchiveException e) {
            missingRefRejected = e.getMessage().contains('must reference all conditions');
        }
        System.assert(missingRefRejected, 'Omitting condition #3 in custom logic must be rejected');

        orCfg.conditions.remove(2);
        System.assertEquals(1, ArchiveController.getEstimate('Account', null, null, JSON.serialize(orCfg)).recordCount);

        // Exercise typed list casting for Id, Date, Datetime, Integer, Boolean
        Map<String, Object> typeBinds = new Map<String, Object>();
        ArchiveFilterService.FilterConfig typedCfg = new ArchiveFilterService.FilterConfig();
        List<Account> accs = [SELECT Id FROM Account LIMIT 2];
        ArchiveFilterService.FilterCondition idCond = new ArchiveFilterService.FilterCondition();
        idCond.fieldName = 'Id'; idCond.operator = 'in'; idCond.value = accs[0].Id + ',' + accs[1].Id;
        ArchiveFilterService.FilterCondition dtCond = new ArchiveFilterService.FilterCondition();
        dtCond.fieldName = 'CreatedDate'; dtCond.operator = 'in'; dtCond.value = '2026-01-01T00:00:00.000Z';
        ArchiveFilterService.FilterCondition intCond = new ArchiveFilterService.FilterCondition();
        intCond.fieldName = 'NumberOfEmployees'; intCond.operator = 'in'; intCond.value = '10,20';
        typedCfg.conditions.addAll(new List<ArchiveFilterService.FilterCondition>{ idCond, dtCond, intCond });
        String typedExpr = ArchiveFilterService.buildConditionExpression('Account', typedCfg, typeBinds);
        System.assert(typedExpr.contains('Id IN :fv1'));
        System.assert(typeBinds.get('fv1') instanceof List<Id>);
        System.assert(typeBinds.get('fv2') instanceof List<Datetime>);
        System.assert(typeBinds.get('fv3') instanceof List<Integer>);

        // 4. Filter-only startArchive auto-populates From_Date__c and To_Date__c
        Test.startTest();
        Id jobId = ArchiveController.startArchive('Account', null, null, JSON.serialize(inCfg));
        Test.stopTest();

        Archive_Job__c job = ArchiveController.getJob(jobId);
        System.assertEquals(2, job.Record_Count__c);
        System.assertEquals(Date.today(), job.From_Date__c);
        System.assertEquals(Date.today(), job.To_Date__c);
        System.assertEquals(2, ms.selections.size());
    }

    @IsTest
    static void filterValidationRejectsBadLogicAndSupportsComboboxAndWildcards() {
        setup(0);
        // Task.Subject is COMBOBOX and must appear in filterable fields
        Boolean hasSubject = false;
        for (ArchiveFilterService.FieldInfo fi : ArchiveFilterService.getFilterableFields('Task')) {
            if (fi.value == 'Subject') {
                hasSubject = true;
                break;
            }
        }
        System.assert(hasSubject, 'Task.Subject (COMBOBOX) must be filterable');

        // Wildcard escaping in contains
        insert new List<Task>{
            new Task(Subject = '100% Done'),
            new Task(Subject = '1000 Done')
        };
        ArchiveFilterService.FilterConfig wcCfg = new ArchiveFilterService.FilterConfig();
        ArchiveFilterService.FilterCondition wc = new ArchiveFilterService.FilterCondition();
        wc.fieldName = 'Subject'; wc.operator = 'contains'; wc.value = '100%';
        wcCfg.conditions.add(wc);
        System.assertEquals(1, ArchiveController.getEstimate('Task', null, null, JSON.serialize(wcCfg)).recordCount);

        // Rejects malformed custom logic tokens & unbalanced parens
        ArchiveFilterService.FilterConfig bad = new ArchiveFilterService.FilterConfig();
        ArchiveFilterService.FilterCondition b1 = new ArchiveFilterService.FilterCondition();
        b1.fieldName = 'Subject'; b1.operator = 'equals'; b1.value = 'A';
        bad.conditions.add(b1);
        for (String expr : new List<String>{ 'DOOR', '(1', '1)', '1 1', '1 AND' }) {
            bad.logic = expr;
            try {
                ArchiveFilterService.buildConditionExpression('Task', bad, new Map<String, Object>());
                System.assert(false, 'should reject invalid logic: ' + expr);
            } catch (ArchiveService.ArchiveException e) {
                System.assert(!String.isBlank(e.getMessage()));
            }
        }

        // Rejects blank dates + no filters, and half-specified dates
        try {
            ArchiveController.getEstimate('Task', null, null, null);
            System.assert(false, 'must require date range or filter');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Created Date range'));
        }
        try {
            ArchiveController.getEstimate('Task', Date.today(), null, null);
            System.assert(false, 'must reject single date');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('both From and To'));
        }
    }

    @IsTest
    static void deleteManifestModeSkipsUnselectedRecords() {
        MockStore ms = setup(3);
        List<Task> tasks = [SELECT Id, CreatedDate FROM Task ORDER BY Id];
        Archive_Job__c job = newJob();
        // Only task[0] was selected and archived; task[1] and task[2] were NOT part of the filter
        ms.selections.add(new Archive_Selection__b(
            Job_Id__c = String.valueOf(job.Id),
            Record_Id__c = String.valueOf(tasks[0].Id)
        ));
        ms.rows.add(new Archive_Record__b(
            Object_Name__c = 'Task',
            Created_Date__c = tasks[0].CreatedDate,
            Record_Id__c = String.valueOf(tasks[0].Id),
            Job_Id__c = String.valueOf(job.Id),
            Data__c = '{}'
        ));
        job.Status__c = 'Archived';
        job.Archived_Count__c = 1;
        update job;

        Test.startTest();
        ArchiveController.startDelete(job.Id);
        Test.stopTest();

        Archive_Job__c done = ArchiveController.getJob(job.Id);
        System.assertEquals('Deleted', done.Status__c);
        System.assertEquals(1, done.Deleted_Count__c);
        System.assertEquals(0, done.Failed_Count__c, 'unselected records must not be counted as failures');
        System.assertEquals(2, [SELECT COUNT() FROM Task]);
    }

    @IsTest
    static void searchArchiveByJobReturnsOnlyThatJobsRows() {
        MockStore ms = setup(2);
        List<Task> tasks = [SELECT Id, CreatedDate FROM Task ORDER BY Id];
        Archive_Job__c jobA = newJob();
        Archive_Job__c jobB = newJob();
        ms.rows.add(new Archive_Record__b(
            Object_Name__c = 'Task', Created_Date__c = tasks[0].CreatedDate,
            Record_Id__c = String.valueOf(tasks[0].Id), Job_Id__c = String.valueOf(jobA.Id),
            Data__c = '{"Subject":"Job A task"}'
        ));
        ms.rows.add(new Archive_Record__b(
            Object_Name__c = 'Task', Created_Date__c = tasks[1].CreatedDate,
            Record_Id__c = String.valueOf(tasks[1].Id), Job_Id__c = String.valueOf(jobB.Id),
            Data__c = '{"Subject":"Job B task"}'
        ));

        ArchiveController.ArchivePage page = ArchiveController.searchArchiveByJob(jobA.Id, null, null);
        System.assertEquals(1, page.rows.size());
        System.assertEquals(String.valueOf(tasks[0].Id), page.rows[0].recordId);
        System.assertEquals('Job A task', page.rows[0].summary);

        // Exercise cursor continuation and edge paths on ArchiveRestoreBatch and ArchiveCleanupBatch
        Datetime past = Datetime.now().addDays(-1);
        ArchiveRestoreBatch rb = new ArchiveRestoreBatch(
            jobA.Id, 'Task', Date.today().addDays(-1), Date.today(), past, '00T000000000000AAA', null
        );
        List<SObject> rbScope = new List<SObject>();
        for (SObject s : rb.start(null)) {
            rbScope.add(s);
        }
        rb.execute(null, new List<SObject>());
        rb.execute(null, rbScope);
        rb.finish(null);

        ArchiveRestoreBatch rbNull = new ArchiveRestoreBatch(jobA.Id, 'Task', null, null);
        rbNull.start(null);
        ArchiveRestoreBatch rbErr = new ArchiveRestoreBatch(jobA.Id, 'NotAllowedObj', Date.today(), Date.today());
        rbErr.execute(null, rbScope);

        ArchiveCleanupBatch cb = new ArchiveCleanupBatch(
            jobA.Id, 'Task', Date.today().addDays(-1), Date.today(),
            Datetime.now().getTime(), 'Restored', past, '00T000000000000AAA', null
        );
        List<SObject> cbScope = new List<SObject>();
        for (SObject s : cb.start(null)) {
            cbScope.add(s);
        }
        cb.execute(null, cbScope);
        cb.finish(null);
    }

    @IsTest
    static void restoreClearsDeletedIdInTextFieldAndRemapsRestoredParents() {
        MockStore ms = setup(0);
        ArchiveService.allowedOverride.add('account');

        // 1. Deleted Contact ID stored in an 18-char text field (like NPSP Contact_Id_for_Role__c)
        Contact doomed = new Contact(LastName = 'Deleted Contact');
        insert doomed;
        Id deletedContactId = doomed.Id;
        delete doomed;

        Account acc = new Account(Name = 'Ref Text Test', AccountNumber = String.valueOf(deletedContactId));
        insert acc;
        Account accQ = [SELECT Id, Name, AccountNumber, CreatedDate FROM Account WHERE Id = :acc.Id];
        ms.rows.add(new Archive_Record__b(
            Object_Name__c = 'Account', Created_Date__c = accQ.CreatedDate,
            Record_Id__c = String.valueOf(accQ.Id),
            Data__c = JSON.serialize(accQ.getPopulatedFieldsAsMap())
        ));
        delete accQ;

        ArchiveRestoreService.Result accRes = ArchiveController.restoreSelected(
            'Account', new List<String>{ String.valueOf(accQ.Id) }, Date.today(), Date.today()
        );
        System.assertEquals(1, accRes.restored, String.join(accRes.messages, '; '));
        System.assertEquals(1, accRes.warnings);
        Account restoredAcc = [SELECT Id, AccountNumber, Legacy_Id__c FROM Account WHERE Legacy_Id__c = :String.valueOf(accQ.Id)];
        System.assertEquals(null, restoredAcc.AccountNumber, 'deleted Contact ID in text field must be cleared');

        // 2. Child Task pointing to the OLD Account ID automatically remaps to the NEW restored Account ID
        String fakeTaskId = '00T000000000999AAA';
        ms.rows.add(new Archive_Record__b(
            Object_Name__c = 'Task', Created_Date__c = Datetime.now(),
            Record_Id__c = fakeTaskId,
            Data__c = JSON.serialize(new Map<String, Object>{
                'Subject' => 'Remapped Child', 'WhatId' => String.valueOf(accQ.Id)
            })
        ));
        ArchiveRestoreService.Result taskRes = ArchiveController.restoreSelected(
            'Task', new List<String>{ fakeTaskId }, Date.today(), Date.today()
        );
        System.assertEquals(1, taskRes.restored, String.join(taskRes.messages, '; '));
        Task restoredTask = [SELECT WhatId FROM Task WHERE Legacy_Id__c = :fakeTaskId];
        System.assertEquals(restoredAcc.Id, restoredTask.WhatId, 'WhatId should remap to the restored parent Account');
    }

    @IsTest
    static void startArchiveRejectsUnsafeAndUnrestorableObjects() {
        setup(0);
        ArchiveService.allowedOverride.add('attachment');
        ArchiveService.allowedOverride.add('note');
        Date d = todayGmt();

        Boolean attachmentRejected = false;
        try {
            ArchiveController.startArchive('Attachment', d, d, null);
        } catch (AuraHandledException e) {
            attachmentRejected = e.getMessage().contains('BASE64');
        }
        System.assert(attachmentRejected, 'Attachment must be rejected because binary bodies cannot be archived');

        Boolean noteRejected = false;
        try {
            ArchiveController.startArchive('Note', d, d, null);
        } catch (AuraHandledException e) {
            noteRejected = e.getMessage().contains('Legacy_Id__c');
        }
        System.assert(noteRejected, 'Note must be rejected because it has no writable Legacy_Id__c');
    }

    @IsTest
    static void deleteFailurePreservesArchivedStatusManifestAndExistingErrorLog() {
        MockStore ms = setup(2);
        Archive_Job__c job = newJob();
        job.Status__c = 'Archived';
        job.Archived_Count__c = 2;
        job.Error_Log__c = 'PRIOR_ARCHIVE_NOTE';
        update job;
        seedSelections(ms, job.Id);

        Test.startTest();
        Database.executeBatch(new ArchiveDeleteBatch(job.Id, 'Task', todayGmt(), todayGmt()), 50);
        Test.stopTest();

        Archive_Job__c updated = ArchiveController.getJob(job.Id);
        System.assertEquals('Archived', updated.Status__c);
        System.assertEquals(0, updated.Deleted_Count__c);
        System.assertEquals(2, updated.Failed_Count__c);
        System.assert(updated.Error_Log__c.contains('PRIOR_ARCHIVE_NOTE'), 'Existing Error_Log__c must be preserved');
        System.assert(updated.Error_Log__c.contains('not found in archive'), 'Delete failure must be appended');
        System.assertEquals(2, ms.readSelections(String.valueOf(job.Id), null, 100).size(),
            'Manifest rows must stay intact so admin can retry delete');
    }

    @IsTest
    static void restoreAccumulatesCountAndRevertsStatusWhenAllFail() {
        MockStore ms = setup(2);
        Date d = todayGmt();
        Archive_Job__c job = new Archive_Job__c(
            Object_Name__c = 'Task', From_Date__c = d, To_Date__c = d,
            Status__c = 'Deleted', Archived_Count__c = 2, Restored_Count__c = 5
        );
        insert job;
        seedArchive(ms, job.Id);
        delete [SELECT Id FROM Task];

        // 1. Successful restore adds to prior Restored_Count__c (5 + 2 = 7)
        ArchiveRestoreBatch rbOk = new ArchiveRestoreBatch(job.Id, 'Task', d, d, 'Deleted');
        List<SObject> scopeOk = new List<SObject>();
        for (SObject s : rbOk.start(null)) {
            scopeOk.add(s);
        }
        rbOk.execute(null, scopeOk);
        rbOk.finish(null);

        Archive_Job__c afterOk = ArchiveController.getJob(job.Id);
        System.assertEquals('Restored', afterOk.Status__c);
        System.assertEquals(7, afterOk.Restored_Count__c);

        // 2. Failing restore reverts status to previousStatus instead of falsely setting Restored
        MockStore msFail = setup(0);
        Archive_Job__c failJob = new Archive_Job__c(
            Object_Name__c = 'Task', From_Date__c = d, To_Date__c = d, Status__c = 'Archived'
        );
        insert failJob;
        msFail.rows.add(new Archive_Record__b(
            Object_Name__c = 'Task', Created_Date__c = Datetime.now(),
            Record_Id__c = '00T000000000123AAA', Job_Id__c = String.valueOf(failJob.Id),
            Data__c = '{invalid-json'
        ));
        ArchiveRestoreBatch rbFail = new ArchiveRestoreBatch(failJob.Id, 'Task', d, d, 'Archived');
        List<SObject> scopeFail = new List<SObject>();
        for (SObject s : rbFail.start(null)) {
            scopeFail.add(s);
        }
        rbFail.execute(null, scopeFail);
        rbFail.finish(null);

        Archive_Job__c afterFail = ArchiveController.getJob(failJob.Id);
        System.assertEquals('Archived', afterFail.Status__c);
        System.assertEquals(1, afterFail.Restore_Failed_Count__c);
    }

    @IsTest
    static void restoreHandlesUnknownRefPrefixAndRequiredLookupInDryRun() {
        MockStore ms = setup(0);
        ArchiveService.allowedOverride.add('opportunitycontactrole');
        ArchiveService.allowedOverride.add('contact');

        // Unknown SObject key prefix in AccountId / text field must not throw NPE
        String fakeTaskId = '00T000000000777AAA';
        ms.rows.add(new Archive_Record__b(
            Object_Name__c = 'Task', Created_Date__c = Datetime.now(),
            Record_Id__c = fakeTaskId,
            Data__c = JSON.serialize(new Map<String, Object>{
                'Subject' => 'Unknown Prefix Test',
                'Description' => '0zz000000000001AAA'
            })
        ));
        ArchiveRestoreService.Result unknownRes = ArchiveRestoreService.process('Task', ms.rows, true);
        System.assertEquals(1, unknownRes.restored, String.join(unknownRes.messages, '; '));

        // Missing required Master-Detail lookup must fail in dry run (not count as restored)
        ArchiveService.allowedOverride.add('npe01__opppayment__c');
        Archive_Record__b missingRequiredPay = new Archive_Record__b(
            Object_Name__c = 'npe01__OppPayment__c', Created_Date__c = Datetime.now(),
            Record_Id__c = 'a01000000000779AAA',
            Data__c = JSON.serialize(new Map<String, Object>{
                'npe01__Payment_Amount__c' => 100,
                'npe01__Opportunity__c' => '006000000000000AAA'
            })
        );
        ArchiveRestoreService.Result reqRes = ArchiveRestoreService.process(
            'npe01__OppPayment__c', new List<Archive_Record__b>{ missingRequiredPay }, true
        );
        System.assertEquals(0, reqRes.restored, 'Record with missing required lookup must not count as restored');
        System.assertEquals(1, reqRes.failed);

        // Missing optional lookup produces a warning and still restores
        Archive_Record__b missingRefTask = new Archive_Record__b(
            Object_Name__c = 'Task', Created_Date__c = Datetime.now(),
            Record_Id__c = '00T000000000778AAA',
            Data__c = JSON.serialize(new Map<String, Object>{
                'Subject' => 'Missing WhatId',
                'WhatId' => '001000000000000AAA'
            })
        );
        ArchiveRestoreService.Result warnRes = ArchiveRestoreService.process(
            'Task', new List<Archive_Record__b>{ missingRefTask }, true
        );
        System.assertEquals(1, warnRes.restored);
        System.assertEquals(1, warnRes.warnings);
    }

    @IsTest
    static void viewerSelectedKeysRestoresByCreatedDatesAndReadOne() {
        MockStore ms = setup(2);
        Archive_Job__c job = newJob();
        seedArchive(ms, job.Id);
        List<Archive_Record__b> archived = new List<Archive_Record__b>(ms.rows);
        delete [SELECT Id FROM Task];

        List<String> keys = new List<String>();
        for (Archive_Record__b r : archived) {
            keys.add(String.valueOf(r.Created_Date__c.getTime()) + '|' + r.Record_Id__c);
        }

        ArchiveRestoreService.Result dry = ArchiveController.dryRunSelectedKeys('Task', keys);
        System.assertEquals(2, dry.restored);

        ArchiveRestoreService.Result actual = ArchiveController.restoreSelectedKeys('Task', keys);
        System.assertEquals(2, actual.restored);
        System.assertEquals(2, [SELECT COUNT() FROM Task WHERE Legacy_Id__c != NULL]);
    }

    @IsTest
    static void relatedRestoreUsesReadOneChecksAccessAndActivityHelpers() {
        MockStore ms = setup(0);
        Account a = new Account(Name = 'Access Parent');
        insert a;
        Task t1 = new Task(Subject = 'Same Sec 1', WhatId = a.Id);
        Task t2 = new Task(Subject = 'Same Sec 2', WhatId = a.Id);
        insert new List<Task>{ t1, t2 };
        Datetime sameSecond = Datetime.now();
        List<Task> inserted = [SELECT Id, Subject, WhatId FROM Task WHERE Id IN :new Set<Id>{ t1.Id, t2.Id }];
        List<String> keys = new List<String>();
        for (Task t : inserted) {
            ms.rows.add(new Archive_Record__b(
                Object_Name__c = 'Task', Created_Date__c = sameSecond,
                Record_Id__c = String.valueOf(t.Id),
                Data__c = JSON.serialize(t.getPopulatedFieldsAsMap())
            ));
            keys.add('Task|' + sameSecond.getTime() + '|' + t.Id);
        }
        delete inserted;

        Test.startTest();
        ArchiveRestoreService.Result r = ArchiveRelatedController.restoreRelatedForParent(a.Id, keys);
        Test.stopTest();

        System.assertEquals(2, r.restored, String.join(r.messages, '; '));
        System.assertEquals(2, [SELECT COUNT() FROM Task WHERE WhatId = :a.Id AND Legacy_Id__c != NULL]);
        System.assertEquals(true, ArchiveService.isActivityObject('Task'));
        System.assertEquals(true, ArchiveService.isActivityObject('Event'));
        System.assertEquals(false, ArchiveService.isActivityObject('Account'));
        System.assertEquals(' ALL ROWS', ArchiveService.allRowsClause('Task'));
        System.assertEquals('', ArchiveService.allRowsClause('Account'));
        System.assert(ArchiveService.endInclusive(todayGmt()) > ArchiveService.startOf(todayGmt()));
        System.assertEquals(null, ArchiveService.batchFailureSummary(null));
        System.assert(ArchiveService.maxJsonLength() >= 32000);
    }

    @IsTest
    static void backupFlushesMidChunkAndHandlesErrors() {
        MockStore ms = setup(3);
        Archive_Job__c job = newJob();
        seedSelections(ms, job.Id);
        Date d = todayGmt();

        // 1. Mid-chunk multi-part flush
        ArchiveBackupBatch.FLUSH_AT_CHARS = 10;
        ArchiveBackupBatch bb = new ArchiveBackupBatch(job.Id, 'Task', d, d);
        List<SObject> scope = new List<SObject>();
        for (SObject s : bb.start(null)) {
            scope.add(s);
        }
        bb.execute(null, scope);
        bb.finish(null);
        ArchiveBackupBatch.FLUSH_AT_CHARS = 750000;

        System.assertEquals('Backed Up', ArchiveController.getJob(job.Id).Status__c);
        System.assert(ArchiveController.getBackupFiles(job.Id).size() >= 2,
            'Mid-chunk flush should produce multiple CSV parts');

        // 2. Missing selected record + exception path inside execute()
        Archive_Job__c failJob = newJob();
        Task doomed = [SELECT Id FROM Task LIMIT 1];
        ms.writeSelections(new List<Archive_Selection__b>{
            new Archive_Selection__b(Job_Id__c = String.valueOf(failJob.Id), Record_Id__c = String.valueOf(doomed.Id))
        });
        delete doomed;

        ArchiveBackupBatch bbMiss = new ArchiveBackupBatch(failJob.Id, 'Task', d, d);
        List<SObject> missScope = new List<SObject>();
        for (SObject s : bbMiss.start(null)) {
            missScope.add(s);
        }
        bbMiss.execute(null, missScope);
        bbMiss.finish(null);
        System.assertEquals('Failed', ArchiveController.getJob(failJob.Id).Status__c);

        // Invalid object hits catch block cleanly
        ArchiveBackupBatch bbErr = new ArchiveBackupBatch(failJob.Id, 'NoSuchObject__c', d, d);
        bbErr.execute(null, missScope);
        bbErr.finish(null);
        System.assertEquals('Failed', ArchiveController.getJob(failJob.Id).Status__c);
    }

    @IsTest
    static void filterCommaSafeInAndLogicHardening() {
        setup(0);
        insert new List<Task>{
            new Task(Subject = 'Call, Follow-up', Status = 'Completed'),
            new Task(Subject = 'Plain Task', Status = 'Completed')
        };

        // Comma-safe IN via FilterCondition.values
        ArchiveFilterService.FilterCondition c = new ArchiveFilterService.FilterCondition();
        c.fieldName = 'Subject';
        c.operator = 'in';
        c.values = new List<String>{ 'Call, Follow-up' };
        ArchiveFilterService.FilterConfig cfg = new ArchiveFilterService.FilterConfig();
        cfg.conditions.add(c);
        System.assertEquals(1, ArchiveController.getEstimate('Task', null, null, JSON.serialize(cfg)).recordCount);

        // Consecutive NOT NOT must be rejected
        ArchiveFilterService.FilterCondition c2 = new ArchiveFilterService.FilterCondition();
        c2.fieldName = 'Status'; c2.operator = 'equals'; c2.value = 'Completed';
        cfg.conditions.add(c2);
        cfg.logic = 'NOT NOT 1 AND 2';
        Boolean repeatedNotRejected = false;
        try {
            ArchiveFilterService.buildConditionExpression('Task', cfg, new Map<String, Object>());
        } catch (ArchiveService.ArchiveException e) {
            repeatedNotRejected = e.getMessage().contains('Cannot repeat NOT');
        }
        System.assert(repeatedNotRejected, 'Consecutive NOT NOT must fail validation');

        // Boolean fields must reject isNull / isNotNull
        ArchiveFilterService.FilterConfig boolCfg = new ArchiveFilterService.FilterConfig();
        ArchiveFilterService.FilterCondition bc = new ArchiveFilterService.FilterCondition();
        bc.fieldName = 'IsRecurrence'; bc.operator = 'isNull';
        boolCfg.conditions.add(bc);
        Boolean boolNullRejected = false;
        try {
            ArchiveFilterService.buildConditionExpression('Task', boolCfg, new Map<String, Object>());
        } catch (ArchiveService.ArchiveException e) {
            boolNullRejected = e.getMessage().contains('not supported');
        }
        System.assert(boolNullRejected, 'Boolean fields must reject isNull');
    }

    @IsTest
    static void controllerCascadeChildrenResetStuckJobAndMultiPageDryRun() {
        MockStore ms = setup(2);
        ArchiveService.allowedOverride.add('account');
        Date d = todayGmt();

        List<String> cascade = ArchiveController.getCascadeDeleteChildren('Account');
        System.assertNotEquals(null, cascade);

        // Stuck Selecting job -> Failed
        Archive_Job__c stuckSel = new Archive_Job__c(
            Object_Name__c = 'Task', From_Date__c = d, To_Date__c = d, Status__c = 'Selecting'
        );
        insert stuckSel;
        Archive_Job__c resetSel = ArchiveController.resetStuckJob(stuckSel.Id);
        System.assertEquals('Failed', resetSel.Status__c);
        System.assert(resetSel.Error_Log__c.contains('MANUAL RESET'));

        // Stuck Deleting job (0 deleted, >0 archived) -> safely reverts to Archived
        Archive_Job__c stuckDel = new Archive_Job__c(
            Object_Name__c = 'Task', From_Date__c = d, To_Date__c = d,
            Status__c = 'Deleting', Archived_Count__c = 3, Deleted_Count__c = 0
        );
        insert stuckDel;
        Archive_Job__c resetDel = ArchiveController.resetStuckJob(stuckDel.Id);
        System.assertEquals('Archived', resetDel.Status__c);

        // Multi-round dry-run helper picks up archived rows cleanly
        seedArchive(ms, resetDel.Id);
        delete [SELECT Id FROM Task];
        ArchiveRestoreService.Result dry = ArchiveController.restoreDryRunJob(resetDel.Id);
        System.assertEquals(2, dry.restored);
    }

    @IsTest
    static void relatedSearchSkipsExistingLinksAndReturnsArchivedOnFirstPage() {
        MockStore ms = setup(0);
        Account a = new Account(Name = 'Skip Existing Parent');
        insert a;

        List<Task> tasks = new List<Task>();
        for (Integer i = 0; i < 8; i++) {
            tasks.add(new Task(Subject = 'Item ' + i, WhatId = a.Id));
        }
        insert tasks;

        Datetime baseDt = Datetime.newInstanceGmt(2020, 1, 1, 0, 0, 0);
        List<Task> sortedTasks = [SELECT Id, Subject FROM Task WHERE WhatId = :a.Id ORDER BY Id];
        for (Integer i = 0; i < sortedTasks.size(); i++) {
            ms.links.add(new Archive_Link__b(
                Parent_Id__c = String.valueOf(a.Id), Object_Name__c = 'Task',
                Created_Date__c = baseDt, Record_Id__c = String.valueOf(sortedTasks[i].Id),
                Summary__c = sortedTasks[i].Subject
            ));
        }
        // Only the last 2 Tasks are actually deleted (archived); first 6 still exist in Salesforce
        delete new List<Task>{ sortedTasks[6], sortedTasks[7] };

        ArchiveRelatedController.RelatedPage page =
            ArchiveRelatedController.searchRelated(a.Id, 'Task', null, null, null, null);
        System.assertEquals(2, page.rows.size(),
            'Should skip still-existing links within SCAN_LIMIT and return deleted archived rows on Page 1');
        System.assertEquals(false, page.hasMore);
    }
}
