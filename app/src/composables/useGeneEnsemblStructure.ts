// app/src/composables/useGeneEnsemblStructure.ts
import { getEnsemblStructure, type EnsemblGeneStructure } from '@/api/external';
import { useGeneExternalSource, type GeneSymbolInput } from './useGeneExternalSource';
import type { ResourceState } from './useResource';

export function useGeneEnsemblStructure(
  symbol: GeneSymbolInput
): ResourceState<EnsemblGeneStructure | null> {
  return useGeneExternalSource(
    'ensembl',
    symbol,
    (gene, signal) => getEnsemblStructure(gene, { signal }),
    (payload) => (Array.isArray(payload.canonical_transcript?.exons) ? payload : undefined)
  );
}
