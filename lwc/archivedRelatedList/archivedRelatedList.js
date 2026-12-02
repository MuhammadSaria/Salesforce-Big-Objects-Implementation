import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { RefreshEvent } from 'lightning/refresh';
import getRelatedObjectOptions from '@salesforce/apex/ArchiveRelatedController.getRelatedObjectOptions';
import searchRelated from '@salesforce/apex/ArchiveRelatedController.searchRelated';
import dryRunRestore from '@salesforce/apex/ArchiveRelatedController.dryRunRestore';
import restoreRelatedForParent from '@salesforce/apex/ArchiveRelatedController.restoreRelatedForParent';

const MAX_SELECTION = 50;

export default class ArchivedRelatedList extends LightningElement {
    @api recordId;

    objectOptions = [];
    selectedObject;
    fromDate;
    toDate;
    rows = [];
    searched = false;
    objectsLoaded = false;
    isLoading = false;
    errorMessage;
    selectedKeys = [];
    cursorStack = [null];
    pageIndex = 0;
    nextCursor;
    hasNextPage = false;
    showRestoreModal = false;
    restorePreview;

    columns = [
        { label: 'Object', fieldName: 'objectLabel' },
        { label: 'Summary', fieldName: 'summary' },
        { label: 'Created Date', fieldName: 'createdDate', type: 'date', typeAttributes: {
            year: 'numeric', month: 'short', day: '2-digit', hour: '2-digit', minute: '2-digit' } },
        { label: 'Source Record Id', fieldName: 'recordId' }
    ];

    connectedCallback() {
        if (this.recordId) {
            this.loadObjects();
        }
    }

    get searchDisabled() {
        return !this.recordId || !this.selectedObject || this.isLoading;
    }
    get hasObjectOptions() {
        return this.objectOptions.length > 0;
    }
    get noRelatedObjects() {
        return this.objectsLoaded && !this.hasObjectOptions && !this.errorMessage;
    }
    get hasRows() {
        return this.rows.length > 0;
    }
    get hasPreviousPage() {
        return this.pageIndex > 0;
    }
    get previousDisabled() {
        return this.isLoading || !this.hasPreviousPage;
    }
    get nextDisabled() {
        return this.isLoading || !this.hasNextPage;
    }
    get showPagination() {
        return this.hasPreviousPage || this.hasNextPage;
    }
    get pageNumber() {
        return this.pageIndex + 1;
    }
    get pageSelectionLimit() {
        const pageKeys = new Set(this.rows.map((r) => r.key));
        const otherPageSelectionCount = this.selectedKeys.filter((key) => !pageKeys.has(key)).length;
        return Math.max(0, MAX_SELECTION - otherPageSelectionCount);
    }
    get disabledRowKeys() {
        if (this.pageSelectionLimit > 0) {
            return [];
        }
        return this.rows.filter((r) => !this.selectedKeys.includes(r.key)).map((r) => r.key);
    }
    get selectedCount() {
        return this.selectedKeys.length;
    }
    get restoreDisabled() {
        return this.selectedKeys.length === 0 || this.isLoading;
    }
    get restoreMessages() {
        return ((this.restorePreview && this.restorePreview.messages) || []).map((text, i) => ({ key: i, text }));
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

    async loadObjects() {
        this.isLoading = true;
        this.errorMessage = null;
        try {
            this.objectOptions = await getRelatedObjectOptions({ parentId: this.recordId });
            if (!this.objectOptions.some((option) => option.value === this.selectedObject)) {
                this.selectedObject = this.objectOptions.length ? this.objectOptions[0].value : undefined;
            }
            if (this.selectedObject) {
                await this.handleSearch();
            } else {
                this.rows = [];
                this.selectedKeys = [];
                this.searched = false;
            }
        } catch (e) {
            this.objectOptions = [];
            this.selectedObject = undefined;
            this.selectedKeys = [];
            this.errorMessage = this.msg(e);
        } finally {
            this.objectsLoaded = true;
            this.isLoading = false;
        }
    }

    async handleSearch() {
        if (!this.selectedObject) {
            return;
        }
        this.cursorStack = [null];
        this.pageIndex = 0;
        this.selectedKeys = [];
        await this.loadPage(null);
    }

    async loadPage(cursor) {
        this.isLoading = true;
        this.errorMessage = null;
        try {
            const page = await searchRelated({
                parentId: this.recordId,
                childObject: this.selectedObject,
                fromDate: this.fromDate || null,
                toDate: this.toDate || null,
                searchText: null,
                cursor
            });
            this.rows = page.rows || [];
            this.nextCursor = page.nextCursor;
            this.hasNextPage = page.hasMore;
            this.searched = true;
        } catch (e) {
            this.rows = [];
            this.nextCursor = null;
            this.hasNextPage = false;
            this.searched = true;
            this.errorMessage = this.msg(e);
        } finally {
            this.isLoading = false;
        }
    }

    async handleNextPage() {
        if (!this.hasNextPage || !this.nextCursor) {
            return;
        }
        this.cursorStack = this.cursorStack.slice(0, this.pageIndex + 1).concat(this.nextCursor);
        this.pageIndex++;
        await this.loadPage(this.nextCursor);
    }

    async handlePreviousPage() {
        if (!this.hasPreviousPage) {
            return;
        }
        this.pageIndex--;
        await this.loadPage(this.cursorStack[this.pageIndex]);
    }

    handleSelection(e) {
        const pageKeys = new Set(this.rows.map((r) => r.key));
        const selectedOnOtherPages = this.selectedKeys.filter((key) => !pageKeys.has(key));
        this.selectedKeys = selectedOnOtherPages.concat(e.detail.selectedRows.map((r) => r.key));
    }

    async handleRestoreClick() {
        this.isLoading = true;
        try {
            this.restorePreview = await dryRunRestore({ keys: this.selectedKeys });
            this.showRestoreModal = true;
        } catch (e) {
            this.toast('Error', this.msg(e), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    closeRestoreModal() {
        this.showRestoreModal = false;
    }

    async handleRestoreConfirm() {
        this.isLoading = true;
        try {
            const r = await restoreRelatedForParent({ parentId: this.recordId, keys: this.selectedKeys });
            this.showRestoreModal = false;
            const variant = r.failed > 0 ? 'warning' : 'success';
            this.toast('Restore finished',
                `Restored ${r.restored}, warnings ${r.warnings}, skipped ${r.alreadyRestored + r.originalStillExists}, failed ${r.failed}.` +
                (r.messages && r.messages.length ? ' ' + r.messages[0] : ''), variant);
            this.dispatchEvent(new RefreshEvent()); // refresh the standard related lists on this page
            await this.loadObjects();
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
