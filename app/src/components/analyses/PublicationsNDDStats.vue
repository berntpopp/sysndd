<!-- src/components/analyses/PublicationsNDDStats.vue -->
<template>
  <AnalysisPanel
    title="NDD publication statistics"
    description="Aggregated journal, author, and keyword counts from curated publications."
  >
    <template #actions>
      <InlineHelpBadge
        id="popover-badge-help-publications-stats"
        aria-label="Explain publication statistics"
      />
      <BPopover target="popover-badge-help-publications-stats" variant="info" triggers="focus">
        <template #title> Publications Statistics </template>
        This bar chart displays counts for selected categories (journal, author/lastname, or
        keywords).
      </BPopover>
    </template>

    <!-- Metrics cards: same markup while loading (values hidden), so nothing jumps; they keep
         the unfiltered totals when Min Count re-filters the chart -->
    <BRow class="mb-3 px-2" :aria-busy="loadingCount ? 'true' : undefined">
      <BCol v-for="(card, index) in metricsCards" :key="index" sm="6" md="3" class="mb-2">
        <BCard :border-variant="card.variant" class="h-100 text-center metrics-card">
          <div class="d-flex flex-column align-items-center">
            <i :class="['bi', card.icon, 'fs-3', `text-${card.variant}`]" aria-hidden="true" />
            <p class="mt-2 mb-1 text-muted small fw-semibold">{{ card.title }}</p>
            <p class="h4 mb-0" :class="{ invisible: !statsData }" :title="card.valueTitle">
              {{ card.value }}
            </p>
          </div>
        </BCard>
      </BCol>
    </BRow>

    <!-- User Interface controls: category selection and min count filter -->
    <BRow>
      <BCol class="my-1" sm="4">
        <BInputGroup prepend="Category" class="mb-1" size="sm">
          <BFormSelect
            v-model="selectedCategory"
            aria-label="Category"
            :options="categoryOptions"
            size="sm"
            @change="generateBarPlot"
          />
        </BInputGroup>
      </BCol>

      <BCol class="my-1" sm="4">
        <BInputGroup prepend="Min Count" class="mb-1" size="sm">
          <BFormInput
            v-model.number="minCount"
            aria-label="Minimum count"
            type="number"
            min="1"
            step="1"
            debounce="500"
            @update:model-value="fetchStats"
          />
        </BInputGroup>
      </BCol>

      <BCol class="my-1" sm="4">
        <small v-if="!loadFailed" class="text-muted">
          Showing {{ filteredItemCount }} items ({{ filteredPublicationCount.toLocaleString() }}
          pubs)
        </small>
      </BCol>
    </BRow>

    <!-- Content with overlay spinner -->
    <div
      class="position-relative chart-scroll"
      tabindex="0"
      role="region"
      aria-label="Publication statistics chart"
    >
      <BSpinner v-if="loadingCount" label="Loading..." class="spinner" />
      <VisualizationState
        v-if="loadFailed"
        failed
        message="The publication statistics could not be loaded."
        @retry="fetchStats"
      />
      <div v-show="!loadingCount && !loadFailed" id="stats_dataviz" class="svg-container" />
    </div>
  </AnalysisPanel>
</template>

<script>
import * as d3 from 'd3';
import { addAxisTitle, countAxis, styleAxisText } from './chartAxes';
import useToast from '@/composables/useToast';
import InlineHelpBadge from '@/components/small/InlineHelpBadge.vue';
import AnalysisPanel from '@/components/analyses/AnalysisPanel.vue';
import VisualizationState from '@/components/gene/VisualizationState.vue';
import { formatLongDate } from '@/utils/dateUtils';

// Typed API clients (W5)
import { getPublicationStats } from '@/api/statistics';
import { escapeHtml } from '@/utils/escapeHtml';
import { createTableRequestOwner } from '@/utils/tableRequestCoordinator';
import { listPublications } from '@/api/publication';

export default {
  name: 'PublicationsNDDStats',
  components: { AnalysisPanel, InlineHelpBadge, VisualizationState },
  setup() {
    const { makeToast } = useToast();
    return { makeToast, requestOwner: createTableRequestOwner() };
  },
  data() {
    return {
      // user selections
      selectedCategory: 'journal', // 'journal' | 'author' | 'keyword'
      categoryOptions: [
        { value: 'journal', text: 'Journal' },
        { value: 'author', text: 'Author (Lastname)' },
        { value: 'keyword', text: 'Keywords' },
      ],

      // Minimum count filter (sent to API for all category filters)
      minCount: 20,

      // data from the stats endpoint
      statsData: null,

      // actual newest publication date (fetched separately)
      newestPublicationDate: null,

      // chart loading state
      loadingCount: true,

      // The newest request failed; the bars still in the DOM belong to an older filter
      loadFailed: false,
    };
  },
  computed: {
    /**
     * metricsCards
     * Computes summary metrics for display in cards above the chart
     * @returns {Array} - Array of card configuration objects
     */
    metricsCards() {
      const pubDates = this.statsData?.publication_date_aggregated || [];
      const currentYear = new Date().getFullYear();

      // Latest year with publications: early in a year the current year is often empty,
      // and a "2026 (YTD) 0" card reads as missing data
      const yearOf = (d) => Number(String(d.Publication_date).substring(0, 4));
      const dated = pubDates.filter((d) => d.Publication_date && Number.isFinite(yearOf(d)));
      const latestYear = dated.length ? Math.max(...dated.map(yearOf)) : currentYear;
      const latestYearPubs = dated
        .filter((d) => yearOf(d) === latestYear)
        .reduce((sum, d) => sum + d.count, 0);

      // 5-Year Average (last 5 complete years: currentYear-6 to currentYear-2)
      // More meaningful than YoY which shows -100% at start of year
      // Excludes current year AND previous year (which may be incomplete if early in year)
      const lastCompleteYear = currentYear - 1;
      const fiveYearData = pubDates.filter((d) => {
        if (!d.Publication_date) return false;
        const year = parseInt(d.Publication_date.substring(0, 4), 10);
        return year >= lastCompleteYear - 4 && year <= lastCompleteYear;
      });
      const yearsWithData = fiveYearData.length;
      const fiveYearTotal = fiveYearData.reduce((sum, d) => sum + d.count, 0);
      const fiveYearAvg = yearsWithData > 0 ? Math.round(fiveYearTotal / yearsWithData) : 0;

      // Total publications
      const totalPubs = pubDates.reduce((sum, d) => sum + d.count, 0);

      // Newest publication date (from separate API call, not aggregated data)
      const newestDate = formatLongDate(this.newestPublicationDate);

      return [
        {
          title: 'Total Publications',
          value: totalPubs.toLocaleString(),
          icon: 'bi-journal-text',
          variant: 'primary',
        },
        {
          title:
            latestYear === currentYear
              ? `Publications ${currentYear} (YTD)`
              : `Publications ${latestYear}`,
          value: latestYearPubs.toLocaleString(),
          icon: 'bi-calendar-event',
          variant: 'success',
        },
        {
          title: '5-Year Avg',
          value: fiveYearAvg > 0 ? `${fiveYearAvg.toLocaleString()}/yr` : '—',
          icon: 'bi-bar-chart-line',
          variant: 'secondary',
        },
        {
          title: 'Newest Publication',
          value: newestDate,
          valueTitle: this.newestPublicationDate || undefined,
          icon: 'bi-clock-history',
          variant: 'info',
        },
      ];
    },
    /**
     * Get the raw data array for the currently selected category
     */
    currentCategoryData() {
      if (!this.statsData) return [];
      if (this.selectedCategory === 'journal') {
        return this.statsData.journal_counts || [];
      } else if (this.selectedCategory === 'author') {
        return this.statsData.last_name_counts || [];
      } else if (this.selectedCategory === 'keyword') {
        return this.statsData.keyword_counts || [];
      }
      return [];
    },
    /**
     * Number of items shown (already filtered by API)
     */
    filteredItemCount() {
      return this.currentCategoryData.length;
    },
    /**
     * Total publications in displayed items (already filtered by API)
     */
    filteredPublicationCount() {
      return this.currentCategoryData.reduce((sum, d) => sum + d.count, 0);
    },
  },
  async mounted() {
    // fetch stats and newest publication date on mount
    await Promise.all([this.fetchStats(), this.fetchNewestPublicationDate()]);
  },
  beforeUnmount() {
    this.requestOwner.dispose();
  },
  methods: {
    /**
     * fetchStats
     * Calls /api/statistics/publication_stats with the user’s selected min counts
     */
    async fetchStats() {
      const intent = this.requestOwner.beginIntent();
      this.loadingCount = true;
      this.loadFailed = false;

      try {
        // use minCount for ALL category filters (API-side filtering only)
        const data = await getPublicationStats({
          min_journal_count: this.minCount,
          min_lastname_count: this.minCount,
          min_keyword_count: this.minCount,
          time_aggregate: 'year',
        });
        if (!this.requestOwner.isCurrent(intent)) return;
        // store entire object in statsData
        this.statsData = data;
        // once loaded, generate bar chart
        this.generateBarPlot();
      } catch (error) {
        if (this.requestOwner.isCurrent(intent)) {
          this.loadFailed = true;
          this.makeToast(error, 'Error fetching publication stats', 'danger');
        }
      } finally {
        if (this.requestOwner.isCurrent(intent)) this.loadingCount = false;
      }
    },

    /**
     * fetchNewestPublicationDate
     * Fetches the actual newest publication date by querying publications sorted by date descending
     */
    async fetchNewestPublicationDate() {
      try {
        const data = await listPublications({
          sort: '-Publication_date',
          page_size: '1',
          fields: 'publication_id,Publication_date',
        });
        if (data?.data?.length > 0) {
          const pubDate = data.data[0].Publication_date;
          // Format the date for display (YYYY-MM-DD)
          this.newestPublicationDate = pubDate || null;
        }
      } catch (error) {
        // Silently fail - the card shows a dash
        console.warn('Failed to fetch newest publication date:', error);
      }
    },

    /**
     * generateBarPlot
     * Builds a bar chart from either journal_counts, last_name_counts, or keyword_counts
     * depending on selectedCategory.
     */
    generateBarPlot() {
      // guard if statsData not loaded
      if (!this.statsData) return;

      // remove old svg, tooltips, and empty messages to prevent duplicates
      d3.select('#stats_dataviz').select('svg').remove();
      d3.select('#stats_dataviz').selectAll('.tooltip').remove();
      d3.select('#stats_dataviz').selectAll('div').remove();

      let data = [];
      let xKey = ''; // 'Journal', 'Lastname', or 'Keywords'

      if (this.selectedCategory === 'journal') {
        data = this.statsData.journal_counts || [];
        xKey = 'Journal';
      } else if (this.selectedCategory === 'author') {
        data = this.statsData.last_name_counts || [];
        xKey = 'Lastname';
      } else if (this.selectedCategory === 'keyword') {
        data = this.statsData.keyword_counts || [];
        xKey = 'Keywords';
      }

      // Data is already filtered by API (min_*_count parameters)

      // Handle empty data
      if (data.length === 0) {
        d3.select('#stats_dataviz')
          .append('div')
          .attr('class', 'text-center text-muted py-5')
          .html(
            `<i class="bi bi-info-circle me-2"></i>No items with count ≥ ${this.minCount}. Try lowering the minimum.`
          );
        return;
      }

      // set dimensions
      const margin = {
        top: 30,
        right: 30,
        bottom: 200,
        left: 130,
      };
      const width = 760 - margin.left - margin.right;
      const height = 500 - margin.top - margin.bottom;

      // append the SVG
      const svg = d3
        .select('#stats_dataviz')
        .append('svg')
        .attr('id', 'pubstats-svg') // optional for referencing in downloads
        .attr('viewBox', '0 0 760 500')
        .attr('preserveAspectRatio', 'xMinYMin meet')
        .append('g')
        .attr('transform', `translate(${margin.left},${margin.top})`);

      // X axis
      const x = d3
        .scaleBand()
        .range([0, width])
        .domain(data.map((d) => d[xKey]))
        .padding(0.2);

      svg
        .append('g')
        .attr('transform', `translate(0,${height})`)
        .call(d3.axisBottom(x))
        .selectAll('text')
        .attr('transform', 'translate(-10,0)rotate(-45)')
        .style('text-anchor', 'end')
        .style('font-size', '12px');

      // max count
      const maxY = d3.max(data, (d) => d.count);
      const y = d3
        .scaleLinear()
        .domain([0, maxY * 1.1])
        .range([height, 0]);
      svg
        .append('g')
        .call(countAxis(d3.axisLeft(y), y))
        .call(styleAxisText);
      addAxisTitle(svg, 'Publications', { x: -height / 2, y: -margin.left + 16, rotate: true });

      // Create a tooltip element with improved styling
      const tooltip = d3
        .select('#stats_dataviz')
        .append('div')
        .style('opacity', 0)
        .attr('class', 'tooltip')
        .style('background-color', 'white')
        .style('border', 'solid 1px #ccc')
        .style('border-radius', '5px')
        .style('padding', '8px')
        .style('position', 'absolute')
        .style('pointer-events', 'none')
        .style('font-size', '0.85rem')
        .style('box-shadow', '0 2px 4px rgba(0,0,0,0.1)');

      /**
       * Mouseover event handler to display tooltip.
       */
      const mouseover = function mouseover() {
        tooltip.style('opacity', 1);
        d3.select(this).style('stroke', 'black').style('opacity', 1);
      };

      /**
       * Mousemove event handler to move the tooltip with the mouse.
       * Uses smart positioning to prevent tooltip from being cut off at edges.
       */
      const mousemove = function mousemove(event, d) {
        const container = document.getElementById('stats_dataviz');
        const containerRect = container.getBoundingClientRect();
        const tooltipWidth = 200; // approximate tooltip width
        const tooltipHeight = 60; // approximate tooltip height
        const offset = 15;

        // Calculate position relative to container
        const mouseX = event.clientX - containerRect.left;
        const mouseY = event.clientY - containerRect.top;

        // Smart positioning: flip to left if too close to right edge
        let left = mouseX + offset;
        if (mouseX + tooltipWidth + offset > containerRect.width) {
          left = mouseX - tooltipWidth - offset;
        }

        // Smart positioning: flip to top if too close to bottom edge
        let top = mouseY + offset;
        if (mouseY + tooltipHeight + offset > containerRect.height) {
          top = mouseY - tooltipHeight - offset;
        }

        // Ensure tooltip doesn't go negative
        left = Math.max(0, left);
        top = Math.max(0, top);

        tooltip
          .html(
            `<strong>${escapeHtml(d[xKey])}</strong><br/>` +
              `Count: <strong>${d.count.toLocaleString()}</strong>`
          )
          .style('left', `${left}px`)
          .style('top', `${top}px`);
      };

      /**
       * Mouseleave event handler to hide the tooltip.
       */
      const mouseleave = function mouseleave() {
        tooltip.style('opacity', 0);
        d3.select(this).style('stroke', 'none');
      };

      // bars
      svg
        .selectAll('mybar')
        .data(data)
        .enter()
        .append('rect')
        .attr('x', (d) => x(d[xKey]))
        .attr('y', (d) => y(d.count))
        .attr('width', x.bandwidth())
        .attr('height', (d) => height - y(d.count))
        .attr('fill', '#69b3a2')
        .on('mouseover', mouseover)
        .on('mousemove', mousemove)
        .on('mouseleave', mouseleave);
    },
  },
};
</script>

<style scoped>
.chart-scroll {
  text-align: center; /* centres the fixed-width chart in wide cards */
  overflow-x: auto;
}
/* min-width = viewBox width: the chart never scales below 1:1, it scrolls on phones */
.svg-container {
  display: inline-block;
  position: relative;
  width: 100%;
  min-width: 760px;
  max-width: 900px;
  vertical-align: top;
  overflow: visible;
}
.svg-container svg {
  display: inline-block;
  position: absolute;
  top: 0;
  left: 0;
}
.spinner {
  width: 2rem;
  height: 2rem;
  margin: 5rem auto;
  display: block;
}
/* tooltip style consistent with your AnalysesPhenotypeCounts.vue */
.tooltip {
  pointer-events: none;
  font-size: 0.9rem;
}
mark {
  display: inline-block;
  line-height: 0em;
  padding-bottom: 0.5em;
  font-weight: bold;
  background-color: #eaadba;
}
/* Metrics card styling */
.metrics-card {
  transition: transform 0.2s ease;
}
.metrics-card:hover {
  transform: translateY(-2px);
}
</style>
