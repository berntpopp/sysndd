// app/src/composables/useGeneMGI.ts
import { getMgiPhenotypes } from '@/api/external';
import type { MGIPhenotypeData } from '@/types/external';
import { useGeneExternalSource, type GeneSymbolInput } from './useGeneExternalSource';
import type { ResourceState } from './useResource';

export function useGeneMGI(symbol: GeneSymbolInput): ResourceState<MGIPhenotypeData | null> {
  return useGeneExternalSource(
    'mgi',
    symbol,
    (gene, signal) => getMgiPhenotypes(gene, { signal }),
    (payload) => (Array.isArray(payload.phenotypes) ? payload : undefined)
  );
}
