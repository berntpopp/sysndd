// app/src/composables/useGeneAlphaFold.ts
import { getAlphafoldStructure } from '@/api/external';
import type { AlphaFoldMetadata } from '@/types/alphafold';
import { useGeneExternalSource, type GeneSymbolInput } from './useGeneExternalSource';
import type { ResourceState } from './useResource';

export function useGeneAlphaFold(symbol: GeneSymbolInput): ResourceState<AlphaFoldMetadata | null> {
  return useGeneExternalSource(
    'alphafold',
    symbol,
    (gene, signal) => getAlphafoldStructure(gene, { signal }),
    (payload) => (typeof payload.pdb_url === 'string' ? payload : undefined)
  );
}
