import { LightningElement, api, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getArchivableObjects from '@salesforce/apex/ArchiveController.getArchivableObjects';
import getJob from '@salesforce/apex/ArchiveController.getJob';
import searchArchive from '@salesforce/apex/ArchiveController.searchArchive';
import searchArchiveByJob from '@salesforce/apex/ArchiveController.searchArchiveByJob';
import dryRunSelectedKeys from '@salesforce/apex/ArchiveController.dryRunSelectedKeys';
import restoreSelectedKeys from '@salesforce/apex/ArchiveController.restoreSelectedKeys';

const OPERATOR_LABELS = {
    equals: '=',
    notEquals: '!=',
    contains: 'contains',
    startsWith: 'starts with',
    greaterThan: '>',
    lessThan: '<',
    greaterOrEqual: '>=',
    lessOrEqual: '<=',
    in: 'IN',
    notIn: 'NOT IN',
    isNull: 'is blank',
    isNotNull: 'is not blank'
};

export default class ArchiveViewer extends LightningElement {
    @api recordId;

    objectOptions = [];
    jobRecord;
    emptyJobMessage;
    selectedObject;
    fromDate;
    toDate;
    rows = [];
    searched = false;
    isLoading = false;
    selectedJson;
    selectedId;
    selectedIds = [];
    selectedKeys = [];
    showRestore = false;
    restoreResult;
    hasMore = false;
    nextCursor;
    pageCursors = [null];

    columns = [
        { label: 'Source Record Id', fieldName: 'recordId' },
        {
            label: 'Created Date', fieldName: 'createdDate', type: 'date',
            typeAttributes: { year: 'numeric', month: 'short', day: '2-digit', hour: '2-digit', minute: '2-digit' }
        },
        { label: 'Summary', fieldName: 'summary' },
        { type: 'button', typeAttributes: { label: 'View JSON', name: 'view', variant: 'base' } }
    ];

    @wire(getArchivableObjects)
    wiredObjects({ data }) {
        if (data) {
            this.objectOptions = data.map((o) => ({ label: o.label, value: o.value }));
        }
    }

    connectedCallback() {
        if (this.recordId) {
            this.loadRecordJob();
        }
    }

    get isRecordPage() {
        return Boolean(this.recordId);
    }
    get showSearchBar() {
        return !this.isRecordPage;
    }
    get containerClass() {
        return this.isRecordPage ? 'slds-card slds-p-around_medium' : '';
    }
    get jobMetaSummary() {
        if (!this.jobRecord) return '';
        const range = this.jobRecord.From_Date__c && this.jobRecord.To_Date__c
            ? `${this.jobRecord.From_Date__c} to ${this.jobRecord.To_Date__c}`
            : 'Dates pending';
        return `${this.jobRecord.Object_Name__c} (${range})`;
    }
    get jobFilterSummary() {
        if (!this.jobRecord || !this.jobRecord.Filter_JSON__c) return '';
        try {
            const cfg = JSON.parse(this.jobRecord.Filter_JSON__c);
            if (!cfg || !Array.isArray(cfg.conditions) || cfg.conditions.length === 0) {
                return '';
            }
            const parts = cfg.conditions.map((c, idx) => {
                const op = OPERATOR_LABELS[c.operator] || c.operator;
                const displayVal = Array.isArray(c.values) && c.values.length ? c.values.join(', ') : c.value;
                const val = c.operator === 'isNull' || c.operator === 'isNotNull' ? '' : ` "${displayVal}"`;
                return `${idx + 1}. ${c.fieldName} ${op}${val}`;
            });
            const logicLabel = cfg.conditions.length > 1 ? ` [${cfg.logic || 'AND'}]` : '';
            return `${parts.join('  |  ')}${logicLabel}`;
        } catch (e) {
            return '';
        }
    }
    get searchDisabled() {
        return this.isLoading || !this.selectedObject || !this.fromDate || !this.toDate;
    }
    get pageNumber() {
        return this.pageCursors.length;
    }
    get previousDisabled() {
        return this.pageCursors.length <= 1 || this.isLoading;
    }
    get nextDisabled() {
        return !this.hasMore || this.isLoading;
    }
    get selectedCount() {
        return this.selectedIds.length;
    }
    get restoreDisabled() {
        return this.selectedIds.length === 0 || this.isLoading;
    }
    get restoreMessages() {
        return ((this.restoreResult && this.restoreResult.messages) || []).map((text, i) => ({ key: i, text }));
    }

    handleObjectChange(e) {
        this.selectedObject = e.detail.value;
    }
    handleFromChange(e) {
        this.fromDate = e.target.value;
    }
    handleToChange(e) {
        this.toDate = e.target.value;
    }

    async loadRecordJob() {
        this.isLoading = true;
        this.emptyJobMessage = null;
        try {
            this.jobRecord = await getJob({ jobId: this.recordId });
            this.selectedObject = this.jobRecord.Object_Name__c;
            this.fromDate = this.jobRecord.From_Date__c;
            this.toDate = this.jobRecord.To_Date__c;
            if (!this.jobRecord.From_Date__c || !this.jobRecord.To_Date__c || !this.jobRecord.Archived_Count__c) {
                this.rows = [];
                this.searched = false;
                this.emptyJobMessage = 'No archived records are available for this job yet.';
                return;
            }
            await this.loadPage(null, [null]);
        } catch (e) {
            this.toast('Error', this.msg(e), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    async handleRefresh() {
        if (this.isRecordPage) {
            await this.loadRecordJob();
        }
    }

    async handleSearch() {
        await this.loadPage(null, [null]);
    }

    async loadPage(cursor, pageCursors) {
        this.isLoading = true;
        try {
            this.selectedIds = [];
            this.selectedKeys = [];
            const page = this.isRecordPage
                ? await searchArchiveByJob({
                    jobId: this.recordId,
                    afterDate: cursor ? cursor.createdDate : null,
                    afterRecordId: cursor ? cursor.recordId : null
                })
                : await searchArchive({
                    objectName: this.selectedObject,
                    fromDate: this.fromDate,
                    toDate: this.toDate,
                    afterDate: cursor ? cursor.createdDate : null,
                    afterRecordId: cursor ? cursor.recordId : null
                });
            this.rows = page.rows || [];
            this.hasMore = page.hasMore;
            this.nextCursor = page.hasMore
                ? { createdDate: page.nextCreatedDate, recordId: page.nextRecordId }
                : null;
            this.pageCursors = pageCursors;
            this.searched = true;
        } catch (e) {
            this.toast('Error', this.msg(e), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    async handleNextPage() {
        if (this.nextCursor && this.hasMore) {
            await this.loadPage(this.nextCursor, [...this.pageCursors, this.nextCursor]);
        }
    }

    async handlePreviousPage() {
        if (this.pageCursors.length > 1) {
            const previousCursors = this.pageCursors.slice(0, -1);
            await this.loadPage(previousCursors[previousCursors.length - 1], previousCursors);
        }
    }

    handleSelection(e) {
        this.selectedIds = e.detail.selectedRows.map((r) => r.recordId);
        this.selectedKeys = e.detail.selectedRows.map((r) => `${new Date(r.createdDate).getTime()}|${r.recordId}`);
    }

    handleRowAction(e) {
        const row = e.detail.row;
        this.selectedId = row.recordId;
        try {
            this.selectedJson = JSON.stringify(JSON.parse(row.json), null, 2);
        } catch (err) {
            this.selectedJson = row.json;
        }
    }

    closeJson() {
        this.selectedJson = null;
        this.selectedId = null;
    }

    async handleRestoreClick() {
        this.isLoading = true;
        try {
            this.restoreResult = await dryRunSelectedKeys(this.restoreParams());
            this.showRestore = true;
        } catch (e) {
            this.toast('Error', this.msg(e), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    closeRestore() {
        this.showRestore = false;
    }

    async handleRestoreConfirm() {
        this.isLoading = true;
        try {
            const r = await restoreSelectedKeys(this.restoreParams());
            this.showRestore = false;
            const variant = r.failed > 0 ? 'warning' : 'success';
            this.toast('Restore finished',
                `Restored ${r.restored}, warnings ${r.warnings}, skipped ${r.alreadyRestored + r.originalStillExists}, failed ${r.failed}.` +
                (r.messages && r.messages.length ? ' ' + r.messages[0] : ''), variant);
            await this.loadPage(this.pageCursors[this.pageCursors.length - 1], this.pageCursors);
        } catch (e) {
            this.toast('Error', this.msg(e), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    restoreParams() {
        return {
            objectName: this.selectedObject,
            keys: this.selectedKeys
        };
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
    msg(e) {
        return (e && e.body && e.body.message) || (e && e.message) || 'Unknown error';
    }
}
