import { LightningElement, api, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { RefreshEvent } from 'lightning/refresh';
import getArchivableObjects from '@salesforce/apex/ArchiveController.getArchivableObjects';
import searchRelated from '@salesforce/apex/ArchiveRelatedController.searchRelated';
import dryRunRestore from '@salesforce/apex/ArchiveRelatedController.dryRunRestore';
import restoreRelated from '@salesforce/apex/ArchiveRelatedController.restoreRelated';

const LIMIT = 200;
const ALL = 'ALL';

export default class ArchivedRelatedList extends LightningElement {
    @api recordId;

    objectOptions = [{ label: 'All objects', value: ALL }];
    selectedObject = ALL;
    fromDate;
    toDate;
    rows = [];
    searched = false;
    isLoading = false;
    errorMessage;
    selectedKeys = [];
    showRestore = false;
    restoreResult;

    columns = [
        { label: 'Object', fieldName: 'objectLabel' },
        { label: 'Summary', fieldName: 'summary' },
        { label: 'Created Date', fieldName: 'createdDate', type: 'date', typeAttributes: {
            year: 'numeric', month: 'short', day: '2-digit', hour: '2-digit', minute: '2-digit' } },
        { label: 'Source Record Id', fieldName: 'recordId' }
    ];

    @wire(getArchivableObjects)
    wiredObjects({ data }) {
        if (data) {
            this.objectOptions = [{ label: 'All objects', value: ALL }]
                .concat(data.map((o) => ({ label: o.label, value: o.value })));
        }
    }

    connectedCallback() {
        if (this.recordId) {
            this.handleSearch();
        }
    }

    get searchDisabled() {
        return !this.recordId || this.isLoading;
    }
    get hasRows() {
        return this.rows.length > 0;
    }
    get maybeTruncated() {
        return this.rows.length >= LIMIT;
    }
    get selectedCount() {
        return this.selectedKeys.length;
    }
    get restoreDisabled() {
        return this.selectedKeys.length === 0 || this.isLoading;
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

    async handleSearch() {
        this.isLoading = true;
        this.errorMessage = null;
        try {
            this.selectedKeys = [];
            this.rows = await searchRelated({
                parentId: this.recordId,
                childObject: this.selectedObject === ALL ? null : this.selectedObject,
                fromDate: this.fromDate || null,
                toDate: this.toDate || null,
                searchText: null
            });
            this.searched = true;
        } catch (e) {
            this.rows = [];
            this.searched = true;
            this.errorMessage = this.msg(e);
        } finally {
            this.isLoading = false;
        }
    }

    handleSelection(e) {
        this.selectedKeys = e.detail.selectedRows.map((r) => r.key);
    }

    async handleRestoreClick() {
        this.isLoading = true;
        try {
            this.restoreResult = await dryRunRestore({ keys: this.selectedKeys });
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
            const r = await restoreRelated({ keys: this.selectedKeys });
            this.showRestore = false;
            const variant = r.failed > 0 ? 'warning' : 'success';
            this.toast('Restore finished',
                `Restored ${r.restored}, warnings ${r.warnings}, skipped ${r.alreadyRestored + r.originalStillExists}, failed ${r.failed}.` +
                (r.messages && r.messages.length ? ' ' + r.messages[0] : ''), variant);
            this.dispatchEvent(new RefreshEvent()); // refresh the standard related lists on this page
            await this.handleSearch();
        } catch (e) {
            this.toast('Error', this.msg(e), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
    msg(e) {
        return (e && e.body && e.body.message) || (e && e.message) || 'Unknown error';
    }
}
