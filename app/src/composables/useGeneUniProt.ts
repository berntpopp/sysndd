// app/src/composables/useGeneUniProt.ts
import { getUniprotDomains, type UniProtData } from '@/api/external';
import { useGeneExternalSource, type GeneSymbolInput } from './useGeneExternalSource';
import type { ResourceState } from './useResource';

export function useGeneUniProt(symbol: GeneSymbolInput): ResourceState<UniProtData | null> {
  return useGeneExternalSource(
    'uniprot',
    symbol,
    (gene, signal) => getUniprotDomains(gene, { signal }),
    (payload) => (Array.isArray(payload.domains) ? payload : undefined)
  );
}
