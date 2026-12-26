// app/src/composables/useGeneRGD.ts
import { getRgdPhenotypes } from '@/api/external';
import type { RGDPhenotypeData } from '@/types/external';
import { useGeneExternalSource, type GeneSymbolInput } from './useGeneExternalSource';
import type { ResourceState } from './useResource';

export function useGeneRGD(symbol: GeneSymbolInput): ResourceState<RGDPhenotypeData | null> {
  return useGeneExternalSource(
    'rgd',
    symbol,
    (gene, signal) => getRgdPhenotypes(gene, { signal }),
    (payload) => (Array.isArray(payload.phenotypes) ? payload : undefined)
  );
}
