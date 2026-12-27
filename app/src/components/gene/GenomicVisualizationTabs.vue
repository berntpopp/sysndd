<!-- src/components/gene/GenomicVisualizationTabs.vue -->
<!--
  Tabbed container for genomic visualizations:
  - Protein View (lollipop plot at amino acid positions)
  - Gene Structure (exon/intron diagram with variants at genomic positions)
  - 3D Structure (AlphaFold model with ClinVar variants)

  Ensures consistent design across all three visualization types:
  - Same heights, fonts, spacing
  - Same ACMG color scheme for variants
  - Responsive viewBox-based SVG sizing
  - Proper containment without overflow
-->
<template>
  <BCard class="shadow-sm border-0 mb-3" body-class="p-0" header-class="py-2 px-3">
    <template #header>
      <div class="d-flex justify-content-between align-items-center flex-wrap gap-2">
        <h2 class="genomic-visualization-title mb-0 fw-bold">
          <i class="bi bi-graph-up" aria-hidden="true" /> Genomic Visualizations
        </h2>
        <span v-if="summaryText" class="text-muted small">
          {{ summaryText }}
        </span>
      </div>
    </template>

    <!-- Tabs container -->
    <div class="visualization-tabs">
      <BTabs
        v-model:index="activeTabIndex"
        pills
        card
        nav-wrapper-class="visualization-nav-wrapper"
        content-class="visualization-content"
      >
        <!-- Tab 1: Protein View (Lollipop Plot) -->
        <BTab title-item-class="visualization-tab-item">
          <template #title>
            <span class="tab-title">
              <i class="bi bi-diagram-3" aria-hidden="true" />
              Protein View
              <BBadge v-if="variantCount > 0" variant="secondary" pill class="ms-1">
                {{ formatCount(variantCount) }}
              </BBadge>
            </span>
          </template>

          <div class="visualization-panel visualization-panel--protein">
            <ProteinLollipopSkeleton v-if="isProteinLoading" />
            <template v-else-if="proteinPlotData">
              <VisualizationState
                v-if="clinvarFailed || uniprotFailed"
                failed
                inline
                :message="
                  clinvarFailed
                    ? CLINVAR_FAILED_MESSAGE
                    : 'Protein domains could not be loaded, so none are shown.'
                "
                @retry="emit('retry')"
              />
              <ProteinDomainLollipopPlot
                :key="geneSymbol"
                :data="proteinPlotData"
                :gene-symbol="geneSymbol"
                @variant-click="handleVariantClick"
              />
            </template>
            <VisualizationState
              v-else-if="clinvarFailed || uniprotFailed"
              failed
              message="Protein domains and variants could not be loaded."
              @retry="emit('retry')"
            />
            <VisualizationState
              v-else
              icon="bi bi-diagram-3"
              message="No protein domain or variant data available"
            />
          </div>
        </BTab>

        <!-- Tab 2: Gene Structure (lazy loaded on activate) -->
        <BTab title-item-class="visualization-tab-item">
          <template #title>
            <span class="tab-title">
              <i class="bi bi-bar-chart-steps" aria-hidden="true" />
              Gene Structure
              <BBadge v-if="exonCount > 0" variant="secondary" pill class="ms-1">
                {{ exonCount }} exons
              </BBadge>
            </span>
          </template>

          <div class="visualization-panel visualization-panel--structure">
            <div v-if="structure.loading.value" class="d-flex justify-content-center py-4">
              <BSpinner small label="Loading gene structure..." />
            </div>
            <template v-else-if="geneStructureData">
              <VisualizationState
                v-if="clinvarFailed"
                failed
                inline
                :message="CLINVAR_FAILED_MESSAGE"
                @retry="emit('retry')"
              />
              <GeneStructurePlotWithVariants
                :key="geneSymbol"
                :gene-data="geneStructureData"
                :variants="genomicVariants.variants"
                :unplaced-count="genomicVariants.unplacedCount"
                :gene-symbol="geneSymbol"
                @variant-click="handleGenomicVariantClick"
              />
            </template>
            <VisualizationState
              v-else-if="structure.error.value"
              failed
              message="The gene structure could not be loaded from Ensembl."
              @retry="structure.refresh()"
            />
            <VisualizationState
              v-else
              icon="bi bi-bar-chart-steps"
              message="No gene structure data available"
            />
          </div>
        </BTab>

        <!-- Tab 3: 3D Structure (lazy loaded on activate) -->
        <BTab
          title-item-class="visualization-tab-item"
          lazy
          @click="onRequest3D"
          @mouseenter="onRequest3D"
        >
          <template #title>
            <span class="tab-title">
              <i class="bi bi-box" aria-hidden="true" />
              3D Structure
            </span>
          </template>

          <!--
            v11.3 W2.4: 3D viewer is the heaviest panel - keep it gated
            until first activation, then cache via `KeepAlive` so the
            WebGL context isn't reinitialised on revisit.
          -->
          <VisualizationState
            v-if="alphafoldError && !alphafoldPdbUrl && !alphafoldLoading"
            failed
            message="The AlphaFold structure could not be loaded."
            @retry="emit('retry')"
          />
          <VisualizationState
            v-else-if="clinvarFailed"
            failed
            inline
            :message="CLINVAR_FAILED_MESSAGE"
            @retry="emit('retry')"
          />
          <div
            v-show="alphafoldPdbUrl || !alphafoldError || alphafoldLoading"
            class="visualization-panel-3d"
          >
            <KeepAlive :max="1">
              <ProteinStructure3D
                v-if="is3DTabActive"
                :key="geneSymbol"
                :gene-symbol="geneSymbol"
                :structure-url="alphafoldPdbUrl"
                :variants="clinvarVariants || []"
                :metadata="alphafoldMetadata"
                :loading="alphafoldLoading"
              />
            </KeepAlive>
          </div>
        </BTab>
      </BTabs>
    </div>
  </BCard>
</template>

<script setup lang="ts">
import { ref, computed, watch } from 'vue';
import { BCard, BTabs, BTab, BBadge, BSpinner } from 'bootstrap-vue-next';
import type { UniProtData } from '@/api/external';
import { useGeneEnsemblStructure } from '@/composables/useGeneEnsemblStructure';
import ProteinDomainLollipopPlot from './ProteinDomainLollipopPlot.vue';
import ProteinLollipopSkeleton from './ProteinLollipopSkeleton.vue';
import GeneStructurePlotWithVariants from './GeneStructurePlotWithVariants.vue';
import ProteinStructure3D from './ProteinStructure3D.vue';
import VisualizationState from './VisualizationState.vue';
import type { ProcessedVariant } from '@/types/protein';
import type { ClinVarVariant } from '@/types/external';
import { processEnsemblResponse, formatGenomicCoordinate } from '@/types/ensembl';
import type { AlphaFoldMetadata } from '@/types/alphafold';
import { formatCount } from '@/utils/displayFormat';
import {
  buildProteinPlotData,
  buildGenomicVariants,
  type GenomicVariant,
} from './genomicVisualizationData';

interface Props {
  geneSymbol: string;
  clinvarVariants: ClinVarVariant[] | null;
  clinvarLoading: boolean;
  clinvarError: string | null;
  uniprotData: UniProtData | null;
  uniprotLoading: boolean;
  uniprotError: string | null;
  /** Chromosome location for coordinate estimation */
  chromosomeLocation?: string;
  /** AlphaFold structure PDB URL (null if no structure) */
  alphafoldPdbUrl: string | null;
  /** Full AlphaFold metadata for model indicator */
  alphafoldMetadata?: AlphaFoldMetadata | null;
  /** AlphaFold data loading state */
  alphafoldLoading: boolean;
  /** AlphaFold data error state */
  alphafoldError: string | null;
}

const props = defineProps<Props>();

const emit = defineEmits<{
  (e: 'variant-click', variant: ProcessedVariant | GenomicVariant): void;
  /** Ask the page to load the sources that failed again */
  (e: 'retry'): void;
  (e: 'request-3d'): void;
}>();

const CLINVAR_FAILED_MESSAGE = 'ClinVar variants could not be loaded, so none are shown.';

const STRUCTURE_TAB = 1;
const THREE_D_TAB = 2;
const activeTabIndex = ref(0);
const is3DTabActive = computed(() => activeTabIndex.value === THREE_D_TAB);

// The Ensembl request waits until the Gene Structure tab is opened for the first time.
const structureOpened = ref(false);
const structure = useGeneEnsemblStructure(
  computed(() => (structureOpened.value ? props.geneSymbol : null))
);
const geneStructureData = computed(() =>
  structure.data.value ? processEnsemblResponse(structure.data.value) : null
);

const isProteinLoading = computed(() => props.clinvarLoading || props.uniprotLoading);

// A failed background refresh keeps the data already shown, which is not a failure to report.
const clinvarFailed = computed(() => props.clinvarError !== null && !props.clinvarVariants);
const uniprotFailed = computed(() => props.uniprotError !== null && !props.uniprotData);

/**
 * Computed: Variant count
 */
const variantCount = computed(() => {
  return props.clinvarVariants?.length || 0;
});

/**
 * Computed: Exon count
 */
const exonCount = computed(() => {
  return geneStructureData.value?.exonCount || 0;
});

/**
 * Computed: Summary text for header
 */
const summaryText = computed(() => {
  const parts: string[] = [];
  if (variantCount.value > 0) {
    parts.push(`${formatCount(variantCount.value)} variants`);
  }
  if (exonCount.value > 0) {
    parts.push(`${exonCount.value} exons`);
  }
  if (geneStructureData.value) {
    parts.push(formatGenomicCoordinate(geneStructureData.value.geneLength));
  }
  return parts.join(' · ');
});

/**
 * Process variants for protein lollipop plot
 */
const proteinPlotData = computed(() =>
  buildProteinPlotData(props.uniprotData, props.clinvarVariants)
);

/**
 * Variants at their genomic positions for the gene structure plot.
 */
const genomicVariants = computed(() =>
  buildGenomicVariants(props.clinvarVariants, structure.data.value)
);

/**
 * Handle variant click from protein plot
 */
function handleVariantClick(variant: ProcessedVariant): void {
  emit('variant-click', variant);
}

/**
 * Handle variant click from gene structure plot
 */
function handleGenomicVariantClick(variant: GenomicVariant): void {
  emit('variant-click', variant);
}

function onRequest3D(): void {
  emit('request-3d');
}

watch(activeTabIndex, (newIndex) => {
  if (newIndex === STRUCTURE_TAB) {
    structureOpened.value = true;
  } else if (newIndex === THREE_D_TAB) {
    emit('request-3d');
  }
});
</script>

<style scoped>
/* Visualization tabs styling */
.genomic-visualization-title {
  font-size: 1rem;
  line-height: 1.2;
}

.visualization-tabs {
  width: 100%;
}

/* Nav wrapper - consistent with scientific plotting conventions */
.visualization-tabs :deep(.visualization-nav-wrapper) {
  background: #f8f9fa;
  border-bottom: 1px solid #dee2e6;
  padding: 8px 12px 0;
}

/* Tab items */
.visualization-tabs :deep(.visualization-tab-item) {
  margin-right: 4px;
}

.visualization-tabs :deep(.visualization-tab-item .nav-link) {
  padding: 6px 12px;
  font-size: 0.85rem;
  border-radius: 4px 4px 0 0;
  color: #495057;
  background: transparent;
  border: 1px solid transparent;
  border-bottom: none;
}

.visualization-tabs :deep(.visualization-tab-item .nav-link:hover) {
  background: #e9ecef;
  border-color: #dee2e6 #dee2e6 transparent;
}

.visualization-tabs :deep(.visualization-tab-item .nav-link.active) {
  background: #fff;
  border-color: #dee2e6 #dee2e6 #fff;
  color: #212529;
  font-weight: 500;
}

/* Tab title styling */
.tab-title {
  display: inline-flex;
  align-items: center;
  gap: 4px;
}

.tab-title i {
  font-size: 0.9rem;
}

/* Content area */
.visualization-tabs :deep(.visualization-content) {
  padding: 0;
  background: #fff;
}

/* Visualization panel - compact height and styling */
.visualization-panel {
  min-height: 200px;
  max-height: 380px;
  overflow-y: auto;
  padding: 6px 12px;
}

.visualization-panel--protein,
.visualization-panel--structure {
  max-height: none;
  overflow-y: visible;
}

/* Visualization panel for 3D structure - full height, no padding */
.visualization-panel-3d {
  height: 500px; /* Fixed height per Phase 45 spec */
  overflow: hidden;
  padding: 0;
}

/* Ensure plots fill container properly */
.visualization-panel :deep(.protein-lollipop-plot),
.visualization-panel :deep(.gene-structure-plot) {
  width: 100%;
}

/* Match plot container styling */
.visualization-panel :deep(.plot-container) {
  width: 100%;
  min-height: 140px;
}

/* Responsive adjustments */
@media (max-width: 768px) {
  .visualization-panel {
    min-height: 180px;
    max-height: 320px;
  }

  .visualization-panel--protein,
  .visualization-panel--structure {
    max-height: none;
    overflow-y: visible;
  }

  .visualization-tabs :deep(.visualization-tab-item .nav-link) {
    padding: 5px 8px;
    font-size: 0.8rem;
  }

  .tab-title .badge {
    display: none;
  }

  .visualization-tabs :deep(.nav-pills) {
    display: flex;
    flex-wrap: nowrap;
    overflow-x: auto;
    -webkit-overflow-scrolling: touch;
    scrollbar-width: none;
    gap: 4px;
    padding-bottom: 4px;
  }

  .visualization-tabs :deep(.nav-pills)::-webkit-scrollbar {
    display: none;
  }

  .visualization-tabs :deep(.visualization-tab-item) {
    flex-shrink: 0;
  }

  .visualization-panel-3d {
    height: auto;
    min-height: 520px;
    overflow: visible;
  }
}
</style>
