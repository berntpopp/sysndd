/**
 * d3-lollipop/lollipop-export.ts
 *
 * SVG/PNG export functions for the D3 lollipop plot.
 * Each function takes the shared LollipopContext and reads `ctx.<prop>`
 * directly to preserve closure semantics.
 */

import { standaloneSvgMarkup, svgToCanvas } from '@/utils/svgToPng';
import type { LollipopContext } from './lollipop-context';

/**
 * Export the plot as SVG string
 */
export function exportSvgFrom(ctx: LollipopContext): string | null {
  const svgNode = ctx.svg?.node();
  return svgNode ? standaloneSvgMarkup(svgNode) : null;
}

/**
 * Export the plot as PNG data URL. Rejects when the SVG cannot be rasterised;
 * resolves null only when nothing has been rendered yet.
 * @param scale - Scale factor for higher resolution (default: 2 for retina)
 */
export async function exportPngFrom(ctx: LollipopContext, scale = 2): Promise<string | null> {
  const svgNode = ctx.svg?.node();
  if (!svgNode) return null;

  const size = {
    width: ctx.innerWidth + ctx.margin.left + ctx.margin.right,
    height: ctx.innerHeight + ctx.margin.top + ctx.margin.bottom,
  };
  return (await svgToCanvas(svgNode, { size, scale })).toDataURL('image/png');
}
