import { describe, expect, it } from 'vitest';
import { phenotypeCountLink, variantCountLink } from './countChartLinks';

const filterOf = (link: string) => new URL(link, 'https://example.org').searchParams.get('filter');

describe('count chart links', () => {
  it('lists the entities the phenotype bar counts, without absent or uncertain terms', () => {
    expect(filterOf(phenotypeCountLink('HP:0001250'))).toBe(
      'contains(ndd_phenotype_word,Yes),any(category,Definitive),any(modifier_phenotype_id,1-HP:0001250,3-HP:0001250,4-HP:0001250)'
    );
  });

  it('lists the entities the variant bar counts', () => {
    expect(filterOf(variantCountLink('VariO:0015'))).toBe(
      'contains(ndd_phenotype_word,Yes),any(category,Definitive),any(vario_id,VariO:0015)'
    );
  });
});
