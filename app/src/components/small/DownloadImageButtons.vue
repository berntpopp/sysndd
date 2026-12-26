<!-- views/components/small/DownloadImageButtons.vue -->
<template>
  <div class="download-buttons">
    <BButton
      v-b-tooltip.hover.bottom
      class="download-button"
      size="sm"
      title="Download as PNG"
      :disabled="downloadingPNG"
      @click="downloadPNG"
    >
      <i v-if="!downloadingPNG" class="bi bi-image" />
      <BSpinner v-if="downloadingPNG" small />
      PNG
    </BButton>
    <BButton
      v-b-tooltip.hover.bottom
      class="download-button"
      size="sm"
      title="Download as SVG"
      :disabled="downloadingSVG"
      @click="downloadSVG"
    >
      <i v-if="!downloadingSVG" class="bi bi-file-earmark" />
      <BSpinner v-if="downloadingSVG" small />
      SVG
    </BButton>
  </div>
</template>

<script>
import { saveAs } from 'file-saver';
import useToast from '@/composables/useToast';
import { canvasToPngBlob, standaloneSvgMarkup, svgToCanvas } from '@/utils/svgToPng';

export default {
  name: 'DownloadImageButtons',
  props: {
    svgId: {
      type: String,
      required: true,
    },
    fileName: {
      type: String,
      default: 'plot',
    },
  },
  setup() {
    const { makeToast } = useToast();
    return { makeToast };
  },
  data() {
    return {
      downloadingPNG: false,
      downloadingSVG: false,
    };
  },
  methods: {
    /** The chart SVG itself, or the one inside the element carrying the id. */
    findSvg() {
      const element = document.getElementById(this.svgId);
      const svg = element?.matches('svg') ? element : element?.querySelector('svg');
      if (!svg) throw new Error('The chart is not ready yet');
      return svg;
    },
    async downloadPNG() {
      this.downloadingPNG = true;
      try {
        const canvas = await svgToCanvas(this.findSvg());
        saveAs(await canvasToPngBlob(canvas), `${this.fileName}.png`);
      } catch (error) {
        this.makeToast(error, 'PNG download failed', 'danger');
      } finally {
        this.downloadingPNG = false;
      }
    },
    async downloadSVG() {
      this.downloadingSVG = true;
      try {
        const svgString = standaloneSvgMarkup(this.findSvg());
        const svgBlob = new Blob([svgString], { type: 'image/svg+xml;charset=utf-8' });
        saveAs(svgBlob, `${this.fileName}.svg`);
      } catch (error) {
        this.makeToast(error, 'SVG download failed', 'danger');
      } finally {
        this.downloadingSVG = false;
      }
    },
  },
};
</script>

<style scoped>
.download-buttons {
  display: inline-block;
}

.download-button {
  margin: 0.1rem 0.1rem; /* Vertical margin for small screens */
}
</style>
