<!-- src/components/analyses/AnalysesPhenotypeFunctionalCorrelation.vue -->
<template>
  <AnalysisPanel
    title="Phenotype & functional clusters correlation"
    description="Heatmap comparing phenotype-derived clusters with STRING functional clusters."
  >
    <template #actions>
      <InlineHelpBadge
        id="popover-badge-help-correlations"
        aria-label="Explain phenotype and functional cluster correlation"
      />
      <BPopover target="popover-badge-help-correlations" variant="info" triggers="focus">
        <template #title> Correlation Heatmap Details </template>
        This heatmap displays the Pearson correlation between pairs of clusters:
        <ul>
          <li><strong>PC #</strong> = Phenotype-based clusters (MCA)</li>
          <li><strong>FC #</strong> = Functional clusters (STRING)</li>
        </ul>
        A correlation of <strong>+1</strong> indicates strong similarity, whereas
        <strong>-1</strong> implies opposite patterns. Hover over cells to see exact values.
      </BPopover>
    </template>

    <!-- content with overlay spinner -->
    <div class="position-relative">
      <!-- A snapshot "being prepared" 503 is a transient, expected state — show
           a friendly panel + retry instead of a raw error toast, mirroring the
           other analysis pages (GeneNetworks / PhenotypeClusters). (#420) -->
      <div v-if="isPreparing" class="error-state text-center p-4">
        <i class="bi bi-hourglass-split text-primary fs-1 mb-3 d-block" />
        <p class="text-muted mb-3">
          This analysis is being prepared and will appear here shortly. This can take a couple of
          minutes after a deploy or data update.
        </p>
        <BButton variant="primary" @click="retryLoad">
          <i class="bi bi-arrow-clockwise me-1" />
          Check again
        </BButton>
      </div>

      <div v-else-if="error" class="error-state text-center p-4">
        <i class="bi bi-exclamation-triangle-fill text-danger fs-1 mb-3 d-block" />
        <p class="text-muted mb-3">
          {{ error }}
        </p>
        <BButton variant="primary" @click="retryLoad">
          <i class="bi bi-arrow-clockwise me-1" />
          Retry
        </BButton>
      </div>

      <template v-else>
        <div id="phenotypeFunctionalCorrelationViz" class="svg-container" />
        <div v-show="loadingCorrelation" class="m-3 text-center">
          <BSpinner label="Loading..." class="spinner" />
          <p>Loading correlation data...</p>
        </div>
      </template>
    </div>
  </AnalysisPanel>
</template>

<script>
/**
 * @fileoverview Vue component to render a correlation heatmap for phenotype
 * and functional clusters (plus optional SFARI). Demonstrates how to add
 * a tooltip, a popover, and a heading with instructions (similar to
 * AnalysesTimePlot).
 */

import useToast from '@/composables/useToast';
import InlineHelpBadge from '@/components/small/InlineHelpBadge.vue';
import AnalysisPanel from '@/components/analyses/AnalysisPanel.vue';
import * as d3 from 'd3';
// import DownloadImageButtons from '@/components/small/DownloadImageButtons.vue'; // If needed

// Typed API client (W5)
import { getPhenotypeFunctionalCorrelation, isSnapshotPreparingError } from '@/api/analysis';
import { escapeHtml } from '@/utils/escapeHtml';

export default {
  name: 'AnalysesPhenotypeFunctionalCorrelation',
  components: { AnalysisPanel, InlineHelpBadge },
  setup() {
    const { makeToast } = useToast();
    return { makeToast };
  },
  data() {
    return {
      loadingCorrelation: false,
      error: null,
      isPreparing: false,
      correlationMatrix: {}, // if needed
      correlationMelted: [], // array of { x, y, value }
    };
  },
  mounted() {
    this.loadCorrelationData();
  },
  methods: {
    /**
     * Fetch correlation data from the new endpoint
     */
    async loadCorrelationData() {
      this.loadingCorrelation = true;
      this.error = null;
      this.isPreparing = false;
      try {
        const data = await getPhenotypeFunctionalCorrelation();
        this.correlationMatrix = data.correlation_matrix;
        this.correlationMelted = data.correlation_melted;
        // Render after the v-else branch (which owns the viz container) is in
        // the DOM, so a retry after an error/preparing state still draws.
        this.$nextTick(() => {
          this.renderHeatmap();
        });
      } catch (err) {
        // A snapshot "being prepared" 503 is a transient, expected state — show a
        // friendly panel instead of a hard error toast. (#420)
        if (isSnapshotPreparingError(err)) {
          this.isPreparing = true;
        } else {
          this.error = err.message || 'Failed to load correlation data. Please try again.';
          this.makeToast(err.message, 'Error fetching correlation data', 'danger');
        }
      } finally {
        this.loadingCorrelation = false;
      }
    },

    /**
     * Retry loading data after an error or while a snapshot is being prepared.
     */
    retryLoad() {
      this.loadCorrelationData();
    },

    /**
     * Render the D3 heatmap
     */
    renderHeatmap() {
      // Clear any old svg
      d3.select('#phenotypeFunctionalCorrelationViz').select('svg').remove();

      // Basic dimensions
      const margin = {
        top: 10,
        right: 50,
        bottom: 80,
        left: 80,
      };
      const width = 400 - margin.left - margin.right;
      const height = 400 - margin.top - margin.bottom;

      // Create SVG
      const svg = d3
        .select('#phenotypeFunctionalCorrelationViz')
        .append('svg')
        .attr('id', 'pheno-func-corr-svg') // For capturing if needed
        .attr(
          'viewBox',
          `0 0 ${width + margin.left + margin.right} ${height + margin.top + margin.bottom}`
        )
        .attr('preserveAspectRatio', 'xMinYMin meet')
        .append('g')
        .attr('transform', `translate(${margin.left},${margin.top})`);

      // Our melted data
      const data = this.correlationMelted;
      // Functional clusters first, then phenotype clusters, each in numeric order.
      const clusterKey = (name) => [name.startsWith('pc_') ? 1 : 0, Number(name.split('_')[1])];
      const clusterNames = Array.from(
        new Set([...data.map((d) => d.x), ...data.map((d) => d.y)])
      ).sort((a, b) => {
        const [ga, na] = clusterKey(a);
        const [gb, nb] = clusterKey(b);
        return ga - gb || na - nb;
      });
      const clusterLabel = (name) => name.replace(/^(fc|pc)_/, (_m, p) => `${p.toUpperCase()} `);

      // Build scales
      const x = d3.scaleBand().domain(clusterNames).range([0, width]).padding(0.01);

      const y = d3.scaleBand().domain(clusterNames).range([0, height]).padding(0.01);

      // X-axis
      svg
        .append('g')
        .attr('class', 'x-axis')
        .attr('transform', `translate(0, ${height})`)
        .call(d3.axisBottom(x).tickSize(0).tickFormat(clusterLabel))
        .selectAll('text')
        .style('text-anchor', 'end')
        .attr('dx', '-.8em')
        .attr('dy', '.15em')
        .attr('transform', 'rotate(-45)');

      // Y-axis
      svg
        .append('g')
        .attr('class', 'y-axis')
        .call(d3.axisLeft(y).tickSize(0).tickFormat(clusterLabel));

      // Color scale: -1..+1
      const colorScale = d3.scaleLinear().domain([-1, 0, 1]).range(['blue', 'white', 'red']);

      // Tooltip
      const tooltip = d3
        .select('#phenotypeFunctionalCorrelationViz')
        .append('div')
        .attr('class', 'tooltip')
        .style('opacity', 0)
        .style('position', 'absolute')
        .style('background-color', 'white')
        .style('border', '1px solid #ccc')
        .style('padding', '5px')
        .style('border-radius', '5px');

      /**
       * Handle mouseover event for each square.
       * @param {Event} event - The event object.
       * @param {Object} d - The data point bound to the rect.
       */
      function handleMouseOver(_event, _d) {
        tooltip.style('opacity', 1);
        d3.select(this).style('stroke', 'black');
      }

      /**
       * Handle mousemove event to update the tooltip position and content.
       * @param {Event} event - The event object.
       * @param {Object} d - The data point bound to the rect.
       */
      function handleMouseMove(event, d) {
        const [mx, my] = d3.pointer(event);
        tooltip
          .html(
            `<strong>${escapeHtml(clusterLabel(d.x))} vs. ${escapeHtml(clusterLabel(d.y))}</strong><br>r = ${Number.isFinite(d.value) ? d3.format('.2f')(d.value) : '—'}`
          )
          .style('left', `${mx + margin.left + 20}px`)
          .style('top', `${my + margin.top}px`);
      }

      /**
       * Handle mouseleave event to hide the tooltip.
       * @param {Event} event - The event object.
       * @param {Object} d - The data point bound to the rect.
       */
      function handleMouseLeave(_event, _d) {
        tooltip.style('opacity', 0);
        d3.select(this).style('stroke', 'none');
      }

      // Draw the squares
      svg
        .selectAll('rect')
        .data(data)
        .enter()
        .append('rect')
        .attr('x', (d) => x(d.x))
        .attr('y', (d) => y(d.y))
        .attr('width', x.bandwidth())
        .attr('height', y.bandwidth())
        .style('fill', (d) => colorScale(d.value))
        // Named functions for the events:
        .on('mouseover', handleMouseOver)
        .on('mousemove', handleMouseMove)
        .on('mouseleave', handleMouseLeave);

      const boundaryIndex = clusterNames.findIndex((d) => d.startsWith('pc_'));
      if (boundaryIndex !== -1) {
        const boundaryX = x(clusterNames[boundaryIndex]);
        const boundaryY = y(clusterNames[boundaryIndex]);
        svg
          .append('line')
          .attr('x1', boundaryX)
          .attr('x2', boundaryX)
          .attr('y1', 0)
          .attr('y2', height)
          .attr('stroke', 'black')
          .attr('stroke-width', 1);
        svg
          .append('line')
          .attr('y1', boundaryY)
          .attr('y2', boundaryY)
          .attr('x1', 0)
          .attr('x2', width)
          .attr('stroke', 'black')
          .attr('stroke-width', 1);
      }
    },
  },
};
</script>

<style scoped>
.svg-container {
  position: relative;
  width: 100%;
  max-width: 600px; /* limit overall max width so it doesn't get too big */
  margin: 0 auto;
  min-height: 400px;
}

.tooltip {
  pointer-events: none;
  z-index: 9999;
}

.spinner {
  width: 2rem;
  height: 2rem;
}

.error-state {
  min-height: 200px;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
}
</style>
