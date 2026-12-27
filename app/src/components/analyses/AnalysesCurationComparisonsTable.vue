<!-- src/components/analyses/AnalysesCurationComparisonsTable.vue -->
<template>
  <TableShell
    title="Curation effort comparisons"
    description="Comparing the presence of a gene in different curation efforts for NDDs."
    :meta="'Genes: ' + formatCount(totalRows)"
    :loading="loading"
  >
    <template #title-actions>
      <InlineHelpBadge
        id="popover-badge-help-comparisons"
        aria-label="Show curation comparison table help"
      />

      <CurationSourcesPopover />
    </template>

    <template #actions>
      <div
        v-if="showFilterControls"
        class="comparison-actions d-flex align-items-center justify-content-end gap-2"
      >
        <BFormCheckbox
          v-model="definitiveOnly"
          v-b-tooltip.hover.bottom
          switch
          size="sm"
          class="definitive-toggle me-2"
          title="Show only genes rated Definitive by every source"
        >
          <span class="small fw-semibold">Definitive in every source</span>
        </BFormCheckbox>

        <TableDownloadLinkCopyButtons
          :downloading="downloading"
          :remove-filters-title="removeFiltersButtonTitle"
          :remove-filters-variant="removeFiltersButtonVariant"
          @request-excel="requestExcel"
          @copy-link="copyLinkToClipboard"
          @remove-filters="removeFilters"
        />
      </div>
    </template>

    <template #toolbar>
      <BRow v-if="!loading">
        <BCol class="my-1" sm="6">
          <BFormGroup class="mb-1 border-dark">
            <BFormInput
              v-if="showFilterControls"
              id="filter-input"
              v-model="filter['any'].content as string | null"
              class="filter-input mb-1 border-dark"
              size="sm"
              type="search"
              placeholder="Search any field by typing here"
              debounce="500"
              @click="removeFilters()"
              @update:model-value="filtered()"
            />
          </BFormGroup>
        </BCol>

        <BCol class="my-1" sm="4">
          <TablePaginationControls
            v-if="totalRows > perPage || showPaginationControls"
            :total-rows="totalRows"
            :initial-per-page="perPage"
            :page-options="pageOptions"
            :current-page="currentPage"
            cursor-paging
            @page-change="handlePageChange"
            @per-page-change="handlePerPageChange"
          />
        </BCol>
      </BRow>
    </template>

    <template #loading>
      <TableLoadingState label="Loading curation comparison table" />
    </template>

    <div class="position-relative">
      <div class="d-none d-md-block">
        <GenericTable
          :items="items"
          :fields="fields"
          :current-page="currentPage"
          :is-busy="isBusy"
          :sort-by="sortBy"
          :sort-desc="sortDesc"
          :stacked-mode="false"
          @update-sort="handleSortUpdate"
        >
          <!-- Column header tooltips -->
          <template #column-header="{ data }">
            <!-- Tooltip via directive VALUE (not :title) so counts update on filter; see AGENTS.md (bvn v-b-tooltip). -->
            <div
              v-b-tooltip.hover.top="
                getTooltipText(
                  fields.find((f) => f.label === data.label) || {
                    key: data.column,
                    label: data.label,
                  }
                )
              "
              :aria-label="data.label"
            >
              {{ headerLabel(data.label) }}
            </div>
          </template>

          <template #filter-controls>
            <td v-for="field in fields" :key="field.key" role="presentation">
              <BFormInput
                v-if="field.filterable"
                v-model="filter[field.key].content as string | null"
                class="filter-input"
                :placeholder="'Filter ' + field.label + '...'"
                :aria-label="`Filter by ${field.label}`"
                debounce="500"
                type="search"
                autocomplete="off"
                @click="removeSearch()"
                @update:model-value="filtered()"
              />

              <BFormSelect
                v-if="field.selectable && field.selectOptions && field.selectOptions.length > 0"
                v-model="filter[field.key].content"
                class="filter-input"
                :aria-label="`Filter by ${field.label}`"
                :options="normalizeSelectOptions(field.selectOptions)"
                size="sm"
                @update:model-value="
                  removeSearch();
                  filtered();
                "
              >
                <template #first>
                  <BFormSelectOption :value="null">Any</BFormSelectOption>
                </template>
              </BFormSelect>

              <!-- Multi-select: temporarily use BFormSelect instead of treeselect for compatibility -->
              <BFormSelect
                v-if="
                  field.multi_selectable && field.selectOptions && field.selectOptions.length > 0
                "
                v-model="filter[field.key].content"
                class="filter-input"
                :aria-label="`Filter by ${field.label}`"
                :options="normalizeSelectOptions(field.selectOptions)"
                size="sm"
                @update:model-value="
                  removeSearch();
                  filtered();
                "
              >
                <template #first>
                  <BFormSelectOption :value="null">Any</BFormSelectOption>
                </template>
              </BFormSelect>
            </td>
          </template>

          <template #cell-symbol="{ row }">
            <GeneBadge
              :symbol="row.symbol"
              :hgnc-id="row.hgnc_id"
              :link-to="'/Genes/' + row.hgnc_id"
              size="sm"
            />
          </template>

          <template #cell-SysNDD="{ row }">
            <CategoryIcon :category="row.SysNDD" size="sm" />
          </template>

          <template #cell-radboudumc_ID="{ row }">
            <CategoryIcon :category="row.radboudumc_ID" size="sm" />
          </template>

          <template #cell-gene2phenotype="{ row }">
            <CategoryIcon :category="row.gene2phenotype" size="sm" />
          </template>

          <template #cell-panelapp="{ row }">
            <CategoryIcon :category="row.panelapp" size="sm" />
          </template>

          <template #cell-sfari="{ row }">
            <CategoryIcon :category="row.sfari" size="sm" />
          </template>

          <template #cell-ndd_genehub="{ row }">
            <CategoryIcon :category="row.ndd_genehub" size="sm" />
          </template>

          <template #cell-orphanet_id="{ row }">
            <CategoryIcon :category="row.orphanet_id" size="sm" />
          </template>

          <template #cell-omim_ndd="{ row }">
            <CategoryIcon :category="row.omim_ndd" size="sm" />
          </template>
        </GenericTable>
      </div>

      <div class="d-md-none">
        <CurationComparisonMobileRows :items="items as Record<string, unknown>[]" />
      </div>
    </div>
  </TableShell>
</template>

<script lang="ts">
// Thin shell: loading, filters, pagination and export live in
// useCurationComparisonsTable.
import { defineComponent } from 'vue';

import GenericTable from '@/components/small/GenericTable.vue';
import InlineHelpBadge from '@/components/small/InlineHelpBadge.vue';
import TableDownloadLinkCopyButtons from '@/components/small/TableDownloadLinkCopyButtons.vue';
import TablePaginationControls from '@/components/small/TablePaginationControls.vue';
import TableLoadingState from '@/components/table/TableLoadingState.vue';
import TableShell from '@/components/table/TableShell.vue';
import CurationComparisonMobileRows from '@/components/analyses/CurationComparisonMobileRows.vue';
import CurationSourcesPopover from '@/components/analyses/CurationSourcesPopover.vue';
import CategoryIcon from '@/components/ui/CategoryIcon.vue';
import GeneBadge from '@/components/ui/GeneBadge.vue';
import { formatCount } from '@/utils/displayFormat';
import { normalizeSelectOptions } from '@/utils/selectOptions';
import { useCurationComparisonsTable } from './useCurationComparisonsTable';

export default defineComponent({
  name: 'AnalysesCurationComparisonsTable',
  components: {
    CurationSourcesPopover,
    GenericTable,
    InlineHelpBadge,
    TableDownloadLinkCopyButtons,
    TablePaginationControls,
    TableLoadingState,
    TableShell,
    CurationComparisonMobileRows,
    CategoryIcon,
    GeneBadge,
  },
  props: {
    showFilterControls: { type: Boolean, default: true },
    showPaginationControls: { type: Boolean, default: true },
    sortInput: { type: String, default: '+symbol' },
    filterInput: { type: String, default: null },
    pageAfterInput: { type: String, default: '0' },
    pageSizeInput: { type: Number, default: 10 },
  },
  setup(props) {
    return {
      ...useCurationComparisonsTable(props),
      formatCount,
      normalizeSelectOptions,
    };
  },
});
</script>

<style scoped>
.btn-group-xs > .btn,
.btn-xs {
  padding: 0.25rem 0.4rem;
  font-size: 0.875rem;
  line-height: 0.5;
  border-radius: 0.2rem;
}
mark {
  display: inline-block;
  line-height: 0em;
  padding-bottom: 0.5em;
  font-weight: bold;
  background-color: #eaadba;
}
.filter-input {
  font-size: 0.875rem;
  color: #495057;
  border-color: #ced4da;
}

/* Nine equal source columns: a compact header size, and wrapping instead of clipping
   (soft hyphen first, mid-word only as a last resort on narrow screens). */
:deep(table.table thead th),
:deep(table.table thead th > div) {
  font-size: 0.8125rem;
  white-space: normal;
  text-overflow: clip;
  overflow-wrap: anywhere;
  hyphens: manual;
}

/* Definitive toggle styles */
.definitive-toggle {
  margin-bottom: 0;
}

.definitive-toggle :deep(.form-check-input) {
  cursor: pointer;
}

.definitive-toggle :deep(.form-check-input:checked) {
  background-color: #198754;
  border-color: #198754;
}
</style>
