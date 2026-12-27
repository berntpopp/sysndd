// composables/useNetworkFilters.ts

/**
 * Composable for network visualization filtering
 *
 * Provides category filtering (Definitive, +Moderate, +Limited) and
 * cluster selection for the network visualization component.
 *
 * Filtering is done client-side using Cytoscape show()/hide() for
 * instant feedback without re-layout.
 */

import { ref, computed, type Ref, type ComputedRef } from 'vue';
import type { Core, NodeSingular } from 'cytoscape';
import { CLUSTER_BOX_MARGIN } from './geneNetworkLayoutOptions';

// Extend Cytoscape types with show/hide methods that exist at runtime
// but are not properly typed in @types/cytoscape
interface CytoscapeElementExtended {
  show(): void;
  hide(): void;
  visible(): boolean;
}

/** Cluster number of a gene; sub-clusters such as "1.2" belong to cluster 1. */
function mainClusterNumber(cluster: number | string): number {
  return typeof cluster === 'string' ? parseInt(cluster.split('.')[0], 10) : cluster;
}

/**
 * Category filter levels (accumulative)
 * - Definitive: Show only Definitive genes
 * - Moderate: Show Definitive + Moderate genes
 * - Limited: Show Definitive + Moderate + Limited genes
 */
export type CategoryFilter = 'Definitive' | 'Moderate' | 'Limited';

/**
 * State and methods returned by the useNetworkFilters composable
 */
export interface NetworkFiltersState {
  /** Current category filter level */
  categoryLevel: Ref<CategoryFilter>;
  /** Set of selected cluster IDs (only used when showAllClusters is false) */
  selectedClusters: Ref<Set<number>>;
  /** Whether to show all clusters or filter by selection */
  showAllClusters: Ref<boolean>;
  /** Apply current filters to the Cytoscape instance */
  applyFilters: (cy: Core) => void;
  /** Computed list of included categories based on current filter level */
  includedCategories: ComputedRef<string[]>;
  /** Reset all filters to defaults */
  resetFilters: () => void;
  /** Get count of visible nodes after applying filters */
  getVisibleNodeCount: (cy: Core) => number;
  /** Get count of visible edges after applying filters */
  getVisibleEdgeCount: (cy: Core) => number;
}

/**
 * Composable for filtering network visualization
 *
 * @returns Filter state and methods
 *
 * @example
 * ```typescript
 * const {
 *   categoryLevel,
 *   selectedClusters,
 *   showAllClusters,
 *   applyFilters,
 *   includedCategories,
 *   resetFilters,
 * } = useNetworkFilters();
 *
 * // Change category filter
 * categoryLevel.value = 'Moderate';
 * applyFilters(cyInstance);
 *
 * // Select specific clusters
 * showAllClusters.value = false;
 * selectedClusters.value = new Set([1, 2, 3]);
 * applyFilters(cyInstance);
 * ```
 */
export function useNetworkFilters(): NetworkFiltersState {
  // Category filter level (accumulative). Defaults to 'Definitive' (highest-
  // confidence tier) to keep the dense network legible; the "X / Y genes" badge
  // and its tooltip make the active filter explicit so the reduced count is clear
  // rather than looking like missing genes.
  const categoryLevel = ref<CategoryFilter>('Definitive');

  // Selected clusters (used when showAllClusters is false)
  const selectedClusters = ref<Set<number>>(new Set());

  // Whether to show all clusters
  const showAllClusters = ref(true);

  /**
   * Computed list of included categories based on current filter level
   * Categories are accumulative: Definitive < +Moderate < +Limited
   */
  const includedCategories = computed<string[]>(() => {
    switch (categoryLevel.value) {
      case 'Definitive':
        return ['Definitive'];
      case 'Moderate':
        return ['Definitive', 'Moderate'];
      case 'Limited':
        // Refuted (4th tier) is intentionally excluded from the network view.
        return ['Definitive', 'Moderate', 'Limited'];
      default:
        return ['Definitive'];
    }
  });

  /**
   * Apply current filters to the Cytoscape instance
   *
   * The wanted visibility is worked out from the node data first and then applied
   * in one batch, touching only nodes whose state changes: every show()/hide()
   * outside a batch restyles and notifies the renderer on its own, which takes
   * hundreds of ms on the full network.
   *
   * Edges are never switched: Cytoscape does not draw or report an edge as visible
   * while one of its genes is hidden. Node positions are kept (no re-layout).
   *
   * Cluster nodes are shown while they have visible genes; plain cluster boxes
   * (stored positions) are also sized to them, as compound parents do on their own.
   *
   * @param cy - Cytoscape instance to apply filters to
   */
  function applyFilters(cy: Core): void {
    if (!cy) return;

    const categories = new Set(includedCategories.value);
    const clusters =
      !showAllClusters.value && selectedClusters.value.size > 0 ? selectedClusters.value : null;
    // Bounds [x1, y1, x2, y2] of each cluster's visible genes, keyed by cluster node id
    const visibleBounds = new Map<string, number[]>();
    const clusterNodes: NodeSingular[] = [];
    const changes: Array<[CytoscapeElementExtended, boolean]> = [];

    const setVisible = (node: NodeSingular, wanted: boolean): void => {
      const element = node as unknown as CytoscapeElementExtended;
      if (element.visible() !== wanted) changes.push([element, wanted]);
    };

    cy.nodes().forEach((node) => {
      const data = node.data();
      if (data.isClusterParent) {
        clusterNodes.push(node);
        return;
      }

      const cluster = mainClusterNumber(data.cluster);
      // Nodes without a category count as Definitive
      const wanted =
        (!data.category || categories.has(data.category)) && (!clusters || clusters.has(cluster));
      setVisible(node, wanted);
      if (!wanted) return;

      const { x, y } = node.position();
      const r = (Number(data.size) || 0) / 2 + CLUSTER_BOX_MARGIN;
      const b = visibleBounds.get(`cluster-${cluster}`);
      if (b) {
        b[0] = Math.min(b[0], x - r);
        b[1] = Math.min(b[1], y - r);
        b[2] = Math.max(b[2], x + r);
        b[3] = Math.max(b[3], y + r);
      } else {
        visibleBounds.set(`cluster-${cluster}`, [x - r, y - r, x + r, y + r]);
      }
    });
    clusterNodes.forEach((box) => setVisible(box, visibleBounds.has(box.id())));

    cy.batch(() => {
      for (const [element, wanted] of changes) {
        if (wanted) element.show();
        else element.hide();
      }
      for (const box of clusterNodes) {
        const b = visibleBounds.get(box.id());
        if (!b || box.data('boxWidth') === undefined) continue;
        box.position({ x: (b[0] + b[2]) / 2, y: (b[1] + b[3]) / 2 });
        box.data({ boxWidth: b[2] - b[0], boxHeight: b[3] - b[1] });
      }
    });
  }

  /**
   * Reset all filters to default values
   */
  function resetFilters(): void {
    categoryLevel.value = 'Definitive';
    selectedClusters.value = new Set();
    showAllClusters.value = true;
  }

  /**
   * Get count of visible gene nodes (excludes cluster parent nodes)
   *
   * @param cy - Cytoscape instance
   * @returns Number of visible gene nodes
   */
  function getVisibleNodeCount(cy: Core): number {
    if (!cy) return 0;
    // Only count gene nodes (not cluster parent nodes)
    return cy
      .nodes()
      .filter(
        (node) =>
          !node.data('isClusterParent') && (node as unknown as CytoscapeElementExtended).visible()
      ).length;
  }

  /**
   * Get count of visible edges
   *
   * @param cy - Cytoscape instance
   * @returns Number of visible edges
   */
  function getVisibleEdgeCount(cy: Core): number {
    if (!cy) return 0;
    return cy.edges().filter((edge) => (edge as unknown as CytoscapeElementExtended).visible())
      .length;
  }

  return {
    categoryLevel,
    selectedClusters,
    showAllClusters,
    applyFilters,
    includedCategories,
    resetFilters,
    getVisibleNodeCount,
    getVisibleEdgeCount,
  };
}

export default useNetworkFilters;
