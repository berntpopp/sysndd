// composables/useUrlParsing.ts

/**
 * @fileoverview Composable for handling URL parsing in Vue components.
 *
 * This composable provides methods to convert filter objects to strings and vice versa,
 * and to parse sorting strings. These functionalities are useful for managing URL
 * parameters in the application, facilitating the interaction with API endpoints,
 * and maintaining the state of components based on URL queries.
 *
 * Usage:
 *   import { useUrlParsing } from '@/composables'
 *
 *   export default {
 *     setup() {
 *       const { filterObjToStr, filterStrToObj, sortStringToVariables } = useUrlParsing()
 *
 *       // Convert filter object to URL string
 *       const filterString = filterObjToStr(filterObject)
 *
 *       // Parse URL string to filter object
 *       const filterObject = filterStrToObj(filterString, standardObject)
 *
 *       // Parse sort string to Bootstrap-Vue-Next format
 *       const { sortBy } = sortStringToVariables('+entity_id')
 *     }
 *   }
 */

/** Filter field structure */
interface FilterField {
  content: string | string[] | null;
  operator: string;
  join_char: string | null;
}

/** Filter object with dynamic keys */
interface FilterObject {
  [key: string]: FilterField;
}

/** Sort result with both new and legacy formats */
interface SortResult {
  sortBy: Array<{ key: string; order: 'asc' | 'desc' }>;
  sortDesc: boolean;
  sortColumn: string;
}

interface UrlParsingMethods {
  filterObjToStr: (filter_object: FilterObject) => string;
  filterStrToObj: (filter_string: string | null, standard_object: FilterObject) => FilterObject;
  sortStringToVariables: (sort_string: string) => SortResult;
}

/** Operators that take a list of values. */
const LIST_OPERATORS = ['any', 'all'];

/**
 * `,'...'` as a whole argument; a quote inside the value is doubled. A single quote
 * in the middle of a word is accepted, too.
 */
const QUOTED_VALUE = /,\s*'(?:[^']|''|'(?!'|\s*(?:[,)]|$)))*'(?=\s*(?:[,)]|$))/g;

/** The end of one clause: a parenthesis and comma in front of the next operator. */
const CLAUSE_END = /\)\s*,(?=\s*[A-Za-z]\w*\()/g;

const quote = (value: string): string => `'${value.replace(/'/g, "''")}'`;

/**
 * Values are written as they are, and quoted only where the API would otherwise
 * read a part of the value as filter syntax.
 */
function serializeContent({ content, operator, join_char }: FilterField): string {
  if (Array.isArray(content)) {
    return content
      .map(String)
      .map((value) => (/,|^\s*'/.test(value) ? quote(value) : value))
      .join(join_char || '');
  }
  const value = String(content);
  if (LIST_OPERATORS.includes(operator)) return value;
  return /\)\s*,|^\s*'/.test(value) ? quote(value) : value;
}

const hasContent = (field: unknown): field is FilterField => {
  if (field !== Object(field)) return false;
  const { content } = field as FilterField;
  if (content === null || content === undefined || content === 'null') return false;
  if (Array.isArray(content)) return content.some((value) => String(value).trim() !== '');
  return typeof content === 'string' ? content.trim() !== '' : true;
};

/**
 * Converts a filter object into a filter string for URL parameters.
 * Fields without a value are left out.
 *
 * @param filter_object - The filter object to convert.
 * @returns `operator(column,value)` clauses joined by commas.
 */
function filterObjToStr(filter_object: FilterObject): string {
  return Object.entries(filter_object)
    .filter(([, field]) => hasContent(field))
    .map(([column, field]) => `${field.operator}(${column},${serializeContent(field)})`)
    .join(',');
}

/** Splits at `separator`, ignoring matches inside quoted values. */
function splitOutsideQuotes(text: string, separator: RegExp): string[] {
  const masked = text.replace(QUOTED_VALUE, (match) => `,${'_'.repeat(match.length - 1)}`);
  const parts: string[] = [];
  let from = 0;
  for (const match of masked.matchAll(separator)) {
    parts.push(text.slice(from, match.index));
    from = match.index + match[0].length;
  }
  parts.push(text.slice(from));
  return parts;
}

function unquote(value: string): string {
  const quoted = /^\s*'([\s\S]*)'\s*$/.exec(value);
  return quoted ? quoted[1].replace(/''/g, "'") : value;
}

/**
 * Converts a filter string, typically from URL parameters, into a filter object.
 * The inverse of `filterObjToStr`: values keep their commas and parentheses.
 *
 * @param filter_string - The filter string to parse.
 * @param standard_object - Fields to return for columns the string does not name.
 */
function filterStrToObj(filter_string: string | null, standard_object: FilterObject): FilterObject {
  if (!filter_string || filter_string === 'null') return standard_object;

  const filter_object: FilterObject = {};
  const clauses = splitOutsideQuotes(filter_string.trim().replace(/\)$/, ''), CLAUSE_END);
  for (const clause of clauses) {
    // A form with one field per column cannot show groups of clauses.
    if (/^\s*(and|or|not)\s*\(/.test(clause)) return standard_object;
    const parsed = /^\s*(\w+)\s*\(\s*(\w+)\s*,([\s\S]*)$/.exec(clause);
    if (!parsed) continue;
    const [, operator, column, value] = parsed;
    const isList = LIST_OPERATORS.includes(operator);
    let content: string | string[] | null;
    if (isList) {
      // A comma followed by a space belongs to a label, not to the list.
      const [, ...values] = splitOutsideQuotes(`,${value.trimStart()}`, /,(?! )/g);
      const labels = values.map(unquote).filter(Boolean);
      content = labels.length > 0 ? labels : null;
    } else {
      content = unquote(value) || null;
    }
    filter_object[column] = { content, operator, join_char: isList ? ',' : null };
  }
  return { ...standard_object, ...filter_object };
}

/**
 * Converts a sorting string into an object with sorting variables.
 * Parses a sorting string and extracts sorting direction and field.
 *
 * Returns Bootstrap-Vue-Next array format for sortBy (used by migrated components)
 * plus legacy sortDesc boolean for backward compatibility.
 *
 * @param sort_string - The sorting string to parse (e.g., '+entity_id' or '-symbol').
 * @returns An object containing:
 *   - sortBy: [{ key, order }] - Bootstrap-Vue-Next array format (primary)
 *   - sortDesc: boolean - legacy format for backward compatibility
 *   - sortColumn: string - column key for legacy access
 */
function sortStringToVariables(sort_string: string): SortResult {
  const sortStr = sort_string.trim();
  const isDesc = sortStr.startsWith('-');
  const columnKey = sortStr.replace('+', '').replace('-', '');

  return {
    // Bootstrap-Vue-Next array format (primary format for migrated components)
    sortBy: [{ key: columnKey, order: isDesc ? 'desc' : 'asc' }],
    // Legacy format for backward compatibility
    sortDesc: isDesc,
    sortColumn: columnKey,
  };
}

export default function useUrlParsing(): UrlParsingMethods {
  return {
    filterObjToStr,
    filterStrToObj,
    sortStringToVariables,
  };
}
