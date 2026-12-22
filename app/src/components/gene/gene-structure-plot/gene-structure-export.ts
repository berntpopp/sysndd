/**
 * gene-structure-plot/gene-structure-export.ts
 *
 * SVG/PNG download functions for the D3 gene-structure plot. Each function
 * takes the shared GeneStructureContext and reads `ctx.<prop>` directly to
 * preserve the original closure semantics (browser download via anchor click).
 */

import { svgToCanvas } from '@/utils/svgToPng';
import type { GeneStructureContext } from './gene-structure-context';

/**
 * Export the plot as a downloaded SVG file
 */
export function downloadSvgFrom(ctx: GeneStructureContext): void {
  if (!ctx.svg) return;

  const svgNode = ctx.svg.node();
  if (!svgNode) return;

  const clonedSvg = svgNode.cloneNode(true) as SVGSVGElement;
  clonedSvg.setAttribute('xmlns', 'http://www.w3.org/2000/svg');

  const serializer = new XMLSerializer();
  const svgString = serializer.serializeToString(clonedSvg);
  const blob = new Blob([svgString], { type: 'image/svg+xml;charset=utf-8' });
  const url = URL.createObjectURL(blob);

  const link = document.createElement('a');
  link.href = url;
  link.download = `${ctx.inputs.geneSymbol}_gene_structure.svg`;
  document.body.appendChild(link);
  link.click();
  document.body.removeChild(link);
  URL.revokeObjectURL(url);
}

/**
 * Export the plot as a downloaded PNG file. Rejects when the browser cannot
 * rasterise the SVG; the component reports that to the user.
 */
export async function downloadPngFrom(ctx: GeneStructureContext): Promise<void> {
  const svgNode = ctx.svg?.node();
  if (!svgNode) return;

  const { width, height } = ctx.layout;
  const canvas = await svgToCanvas(svgNode, { size: { width, height } });

  const link = document.createElement('a');
  link.href = canvas.toDataURL('image/png');
  link.download = `${ctx.inputs.geneSymbol}_gene_structure.png`;
  document.body.appendChild(link);
  link.click();
  document.body.removeChild(link);
}
