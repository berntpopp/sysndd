<!-- src/components/analyses/AnalysesTimePlot.vue -->
<template>
  <AnalysisPanel
    title="Curated Counts Timeline"
    description="Interactive timeline by aggregation and grouping."
  >
    <template #actions>
      <InlineHelpBadge
        id="popover-badge-help-timeplot"
        aria-label="Explain entities over time plot"
      />
      <BPopover target="popover-badge-help-timeplot" variant="info" triggers="focus">
        <template #title> Time Plot Details </template>
        This section provides a dynamic visualization of the number of neurodevelopmental disorder
        (NDD) entities and genes over time. The plot can be customized by aggregation type and
        grouping criteria. Hover over the points to see detailed information, and use the legend to
        filter the categories displayed.
      </BPopover>
      <DownloadImageButtons :svg-id="'timeplot-svg'" :file-name="'entities_over_time'" />
    </template>
    <BRow>
      <!-- column 1 -->
      <BCol class="my-1">
        <BInputGroup prepend="Aggregation" class="mb-1" size="sm">
          <BFormSelect
            v-model="selected_aggregate"
            input-id="aggregate-select"
            aria-label="Aggregation"
            :options="aggregate_list"
            text-field="text"
            size="sm"
          />
        </BInputGroup>

        <BInputGroup prepend="Grouping" class="mb-1" size="sm">
          <BFormSelect
            v-model="selected_group"
            input-id="group-select"
            aria-label="Grouping"
            :options="filteredGroupList"
            text-field="text"
            size="sm"
          />
        </BInputGroup>
      </BCol>
    </BRow>
    <!-- User Interface controls -->

    <!-- Content with overlay spinner -->
    <div
      class="position-relative chart-scroll"
      tabindex="0"
      role="region"
      aria-label="Entities over time chart"
    >
      <BSpinner v-if="loadingData" label="Loading..." class="spinner" />
      <VisualizationState
        v-if="loadFailed"
        failed
        message="The curated counts could not be loaded."
        @retry="loadData"
      />
      <div v-show="!loadingData && !loadFailed" id="my_dataviz" class="svg-container" />
    </div>
  </AnalysisPanel>
</template>

<script>
import { useToast, useText } from '@/composables';
import DownloadImageButtons from '@/components/small/DownloadImageButtons.vue';
import InlineHelpBadge from '@/components/small/InlineHelpBadge.vue';
import AnalysisPanel from '@/components/analyses/AnalysisPanel.vue';
import VisualizationState from '@/components/gene/VisualizationState.vue';
import * as d3 from 'd3';
import { addAxisTitle, countAxis, styleAxisText } from './chartAxes';

// Typed API client (W5)
import { getEntitiesOverTime } from '@/api/statistics';
import { createTableRequestOwner } from '@/utils/tableRequestCoordinator';

export default {
  name: 'AnalysesTimePlot',
  components: {
    AnalysisPanel,
    DownloadImageButtons,
    InlineHelpBadge,
    VisualizationState,
  },
  setup() {
    const { makeToast } = useToast();
    const text = useText();

    return {
      makeToast,
      ...text,
      requestOwner: createTableRequestOwner(),
    };
  },
  data() {
    return {
      aggregate_list: [
        { value: 'entity_id', text: 'Entity ID' },
        { value: 'symbol', text: 'Symbol' },
      ],
      selected_aggregate: 'entity_id',
      group_list: [
        { value: 'category', text: 'Category' },
        { value: 'inheritance_filter', text: 'Inheritance Filter' },
        { value: 'inheritance_multiple', text: 'Inheritance Multiple' },
      ],
      selected_group: 'category',
      // BUG-06 fix: Removed inheritance filter to match homepage stats
      // Homepage (/category_count) uses ndd_phenotype==1 without inheritance filter
      // This ensures "same source of truth" across homepage, chart, and filtered pages
      filter_string: 'contains(ndd_phenotype_word,Yes)',
      items: [],
      itemsMeta: [],
      loadingData: true, // Added loading state
      loadFailed: false,
    };
  },
  computed: {
    filteredGroupList() {
      if (this.selected_aggregate === 'entity_id') {
        return this.group_list.filter((group) => group.value !== 'inheritance_multiple');
      }
      return this.group_list;
    },
  },
  watch: {
    selected_aggregate(newVal, oldVal) {
      if (newVal !== oldVal) {
        // Resetting the grouping loads the data; do not load twice.
        if (this.selected_group === 'category') this.loadData();
        else this.selected_group = 'category';
      }
    },
    selected_group() {
      this.loadData();
    },
  },
  mounted() {
    this.loadData();
  },
  beforeUnmount() {
    this.requestOwner.dispose();
  },
  methods: {
    async loadData() {
      // Only the latest selection may draw: the links combine its grouping with the data.
      const intent = this.requestOwner.beginIntent();
      this.loadingData = true;
      this.loadFailed = false;

      try {
        const data = await getEntitiesOverTime({
          aggregate: this.selected_aggregate,
          group: this.selected_group,
          filter: this.filter_string,
        });

        if (!this.requestOwner.isCurrent(intent)) return;
        this.items = data.data;
        this.itemsMeta = data.meta;

        this.generateGraph();
      } catch (e) {
        if (!this.requestOwner.isCurrent(intent)) return;
        // The previous plot belongs to another selection: neither show nor export it.
        this.loadFailed = true;
        d3.select('#my_dataviz').selectAll('*').remove();
        this.makeToast(e, 'Error', 'danger');
      } finally {
        if (this.requestOwner.isCurrent(intent)) this.loadingData = false;
      }
    },
    /**
     * Calculate the first day of the next month from a given date string.
     * The API uses floor-based monthly aggregation, so "2025-02-01" represents
     * all entries from Feb 1-28. To include the full month in our filter,
     * we use lessThan(entry_date, nextMonthFirstDay).
     * Calendar arithmetic in UTC, so the result does not depend on the time zone.
     */
    getNextMonthFirstDay(dateStr) {
      const [year, month] = dateStr.split('-').map(Number);
      // Date.UTC counts months from 0, so the 1-based month is already the next one
      return new Date(Date.UTC(year, month, 1)).toISOString().split('T')[0];
    },
    generateLink(d) {
      // BUG-06 fix: Include the same filter_string used by the API call
      // to ensure chart counts match linked page counts (same source of truth)
      let baseUrl = '/Entities/?sort=entity_id&filter=';
      if (this.selected_aggregate === 'symbol') {
        baseUrl = '/Genes/?sort=symbol&filter=';
      }

      // Use lessThan with next month's first day to include the entire month
      // This matches the API's floor-based monthly aggregation
      const nextMonthFirstDay = this.getNextMonthFirstDay(d.entry_date_text);
      const dateFilter = `lessThan(entry_date,${nextMonthFirstDay})`;
      let groupFilter = '';

      if (this.selected_group === 'category') {
        groupFilter = `any(category,${d.group})`;
      } else if (
        this.selected_group === 'inheritance_filter' ||
        this.selected_group === 'inheritance_multiple'
      ) {
        const groupText = d.group
          .split(' | ')
          .map((term) => `${term} inheritance`)
          .join(',');
        groupFilter =
          this.selected_group === 'inheritance_multiple'
            ? `all(hpo_mode_of_inheritance_term_name,${groupText})`
            : `any(hpo_mode_of_inheritance_term_name,${groupText})`;
      }

      // Include filter_string to match API query filters (NDD phenotype + inheritance)
      return `${baseUrl}${this.filter_string},${groupFilter},${dateFilter}`;
    },
    generateGraph() {
      // based on https://d3-graph-gallery.com/graph/connectedscatter_legend.html and https://d3-graph-gallery.com/graph/connectedscatter_tooltip.html
      // responsive styling based on https://chartio.com/resources/tutorials/how-to-resize-an-svg-when-the-window-is-resized-in-d3-js/

      // set the dimensions and margins of the graph
      const margin = {
        top: 50,
        right: 50,
        bottom: 50,
        left: 64,
      };
      const width = 600 - margin.left - margin.right;
      const height = 400 - margin.top - margin.bottom;

      // first remove the previous svg and its tooltip
      d3.select('#my_dataviz').selectAll('*').remove();

      // append the svg object to the body of the page
      const svg = d3
        .select('#my_dataviz')
        .append('svg')
        .attr('id', 'timeplot-svg') // Added id for easier selection
        .attr('viewBox', '0 0 600 400')
        .attr('preserveAspectRatio', 'xMinYMin meet')
        .classed('svg-content', true)
        .append('g')
        .attr('transform', `translate(${margin.left},${margin.top})`);

      const data = this.items.map((item) => ({
        group: item.group,
        class: item.group.replace(/[ |]/g, '_'),
        values: item.values.map((value) => ({
          group: item.group,
          cumulative_count: value.cumulative_count,
          entry_date_text: value.entry_date,
          entry_date: d3.timeParse('%Y-%m-%d')(value.entry_date),
        })),
      }));

      // generate array of all categories
      const allCategories = this.items.map((item) => item.group);
      const maxCount = this.itemsMeta[0].max_cumulative_count;

      // A color scale: one color for each group
      const myColor = d3.scaleOrdinal().domain(allCategories).range(d3.schemeSet2);

      // Add X axis --> it is a date format
      const x = d3
        .scaleTime()
        .domain(d3.extent(data[0].values, (d) => d.entry_date))
        .range([0, width]);

      svg
        .append('g')
        .attr('transform', `translate(0,${height})`)
        .call(d3.axisBottom(x))
        .call(styleAxisText);

      // Add Y axis
      const y = d3.scaleLinear().domain([0, maxCount]).range([height, 0]);

      svg
        .append('g')
        .call(countAxis(d3.axisLeft(y), y))
        .call(styleAxisText);
      addAxisTitle(svg, 'Entry date', { x: width / 2, y: height + 40 });
      addAxisTitle(
        svg,
        this.selected_aggregate === 'symbol' ? 'Cumulative genes' : 'Cumulative entities',
        { x: -height / 2, y: -margin.left + 14, rotate: true }
      );

      // Add the lines
      const line = d3
        .line()
        .x((d) => x(+d.entry_date))
        .y((d) => y(+d.cumulative_count));

      svg
        .selectAll('myLines')
        .data(data)
        .join('path')
        .attr('class', (d) => d.class)
        .attr('d', (d) => line(d.values))
        .attr('stroke', (d) => myColor(d.group))
        .style('stroke-width', 4)
        .style('fill', 'none');

      // create a tooltip
      const tooltip = d3
        .select('#my_dataviz')
        .append('div')
        .style('opacity', 0)
        .attr('class', 'tooltip')
        .style('background-color', 'white')
        .style('border', 'solid')
        .style('border-width', '1px')
        .style('border-radius', '5px')
        .style('padding', '2px');

      // Three functions that change the tooltip when user hover / move / leave a cell
      const mouseover = function mouseover(_event, _d) {
        tooltip.style('opacity', 1);
        d3.select(this).style('stroke', 'black');
      };

      const mousemove = function mousemove(event, d) {
        tooltip
          .html(`Count: ${d.cumulative_count}<br>Date: ${d.entry_date_text}`)
          .style('left', `${event.clientX + 20}px`)
          .style('top', `${event.clientY + 20}px`);
      };

      const mouseleave = function mouseleave(_event, _d) {
        tooltip.style('opacity', 0);
        d3.select(this).style('stroke', 'white');
      };

      // Add the points
      svg
        // First we need to enter in a group
        .selectAll('myDots')
        .data(data)
        .enter()
        .append('g')
        .style('fill', (d) => myColor(d.group))
        .attr('class', (d) => d.class)
        // Second we need to enter in the 'values' part of this group
        .selectAll('myPoints')
        .data((d) => d.values)
        .enter()
        .append('a')
        .attr('xlink:href', (d) => this.generateLink(d)) // <- Use generateLink method here
        .attr(
          'aria-label',
          (d) => `Link to entities filtered before entry date ${d.entry_date_text}`
        )
        .style('text-decoration', 'none') // <- Ensure no text decoration on links
        .append('circle')
        .attr('cx', (d) => x(d.entry_date))
        .attr('cy', (d) => y(d.cumulative_count))
        .attr('r', 5)
        .attr('stroke', 'white')
        .style('fill', (d) => myColor(d.group))
        .on('mouseover', mouseover)
        .on('mousemove', mousemove)
        .on('mouseleave', mouseleave);

      // function for clickable legend
      const clicklegend = function clicklegend(event, d) {
        // is the element currently visible?
        const currentOpacity = d3.selectAll(`.${d.class}`).style('opacity');

        // Change the opacity: from 0 to 1 or from 1 to 0
        d3.selectAll(`.${d.class}`)
          .transition()
          .style('opacity', currentOpacity === '1' ? '0' : '1');
      };

      // Add a legend (interactive)
      svg
        .selectAll('myLegend')
        .data(data)
        .join('g')
        .append('text')
        .attr('x', 30)
        .attr('y', (d, i) => 30 + i * 20)
        .text((d) => d.group)
        .style('fill', (d) => myColor(d.group))
        .style('font-size', 15)
        .style('cursor', 'pointer')
        .on('click', clicklegend);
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
  min-width: 600px;
  max-width: 800px;
  vertical-align: top;
  overflow: hidden;
}
.svg-content {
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
mark {
  display: inline-block;
  line-height: 0em;
  padding-bottom: 0.5em;
  font-weight: bold;
  background-color: #eaadba;
}
</style>
