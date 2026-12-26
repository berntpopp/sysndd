export interface PubtatorGeneFilterField {
  content: string | string[] | null;
  operator: string;
  join_char: string | null;
}

export type PubtatorGeneFilter = Record<string, PubtatorGeneFilterField>;

export function createDefaultPubtatorGeneFilter(): PubtatorGeneFilter {
  return {
    any: { content: null, join_char: null, operator: 'contains' },
    gene_name: { content: null, join_char: null, operator: 'contains' },
    gene_symbol: { content: null, join_char: null, operator: 'contains' },
    gene_normalized_id: { content: null, join_char: null, operator: 'contains' },
    hgnc_id: { content: null, join_char: null, operator: 'contains' },
    publication_count: { content: null, join_char: null, operator: 'greaterThanOrEqual' },
    oldest_pub_date: { content: null, join_char: null, operator: 'greaterThanOrEqual' },
    is_novel: { content: null, join_char: null, operator: 'equals' },
  };
}

/** Select value for a linked filter that none of the offered choices stands for. */
export const CUSTOM_CHOICE = 'custom';

function cutoffDate(years: string, today: Date = new Date()): string {
  const cutoff = new Date(today);
  cutoff.setFullYear(cutoff.getFullYear() - parseInt(years, 10));
  return cutoff.toISOString().split('T')[0];
}

export function applyPubtatorGenePrioritizationFilters(
  filter: PubtatorGeneFilter,
  options: {
    minPublications: string;
    dateRangeYears: string;
    today?: Date;
  }
): PubtatorGeneFilter {
  const nextFilter = {
    ...filter,
    publication_count: { ...filter.publication_count },
    oldest_pub_date: { ...filter.oldest_pub_date },
  };

  // CUSTOM_CHOICE keeps the value that came with the link.
  if (options.minPublications !== CUSTOM_CHOICE) {
    nextFilter.publication_count.content =
      options.minPublications === 'all' ? null : options.minPublications;
  }
  if (options.dateRangeYears === 'all') {
    nextFilter.oldest_pub_date.content = null;
  } else if (options.dateRangeYears !== CUSTOM_CHOICE) {
    nextFilter.oldest_pub_date.content = cutoffDate(options.dateRangeYears, options.today);
  }

  return nextFilter;
}

/** Values the prioritization selects offer besides "all". */
export const MIN_PUBLICATION_CHOICES = ['2', '5', '10'];
export const DATE_RANGE_YEAR_CHOICES = ['1', '2', '5'];

/**
 * The select values that stand for a filter opened from a link. The inverse of
 * `applyPubtatorGenePrioritizationFilters`: without it, changing one select
 * would drop the other half of the linked filter.
 */
export function readPubtatorGenePrioritization(
  filter: PubtatorGeneFilter,
  today: Date = new Date()
): { minPublications: string; dateRangeYears: string } {
  const count = String(filter.publication_count.content ?? '');
  const since = String(filter.oldest_pub_date.content ?? '');
  const years = DATE_RANGE_YEAR_CHOICES.find((choice) => cutoffDate(choice, today) === since);
  return {
    minPublications: MIN_PUBLICATION_CHOICES.includes(count)
      ? count
      : count
        ? CUSTOM_CHOICE
        : 'all',
    dateRangeYears: years ?? (since ? CUSTOM_CHOICE : 'all'),
  };
}
