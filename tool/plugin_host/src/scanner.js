// The title helpers Seanime gives extensions, matching their documented
// behaviour closely enough for search and ranking.

const romans = { ii: 2, iii: 3, iv: 4, v: 5, vi: 6, vii: 7, viii: 8, ix: 9 };
const noise = new Set(['the', 'a', 'an', 'of', 'to', 'in', 'and', 'tv', 'ova', 'ona', 'movie', 'season', 'part', 'cour', 'no']);

const plain = (title) =>
  String(title ?? '')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/['’`]/g, '')
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .trim();

function extractSeasonNumber(title) {
  const text = plain(title);
  const match =
    /\bseason (\d{1,2})\b/.exec(text) ??
    /\bs(\d{1,2})(?:e\d+)?\b/.exec(text) ??
    /\b(\d{1,2})(?:st|nd|rd|th) season\b/.exec(text) ??
    /(\d{1,2})期/.exec(text);
  if (match) return Number(match[1]);
  const last = text.split(' ').pop();
  if (romans[last]) return romans[last];
  const trailing = /\D (\d)$/.exec(text);
  return trailing && !/\b(part|cour) \d$/.test(text) ? Number(trailing[1]) : -1;
}

function extractPartNumber(title) {
  const text = plain(title);
  const match =
    /\b(?:part|cour) (\d{1,2})\b/.exec(text) ??
    /\b(\d{1,2})(?:st|nd|rd|th) (?:part|cour)\b/.exec(text);
  if (match) return Number(match[1]);
  const roman = /\bpart (ii|iii|iv|v|vi)\b/.exec(text);
  return roman ? romans[roman[1]] : -1;
}

const extractYear = (title) => {
  const match = /\b(19[5-9]\d|20\d\d)\b/.exec(String(title ?? ''));
  return match ? Number(match[1]) : -1;
};

const baseTitle = (title) =>
  plain(title)
    .replace(/\b(?:season|part|cour) (?:\d{1,2}|ii|iii|iv|v|vi)\b/g, ' ')
    .replace(/\b\d{1,2}(?:st|nd|rd|th) (?:season|part|cour)\b/g, ' ')
    .replace(/\bs\d{1,2}\b/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();

const getSignificantTokens = (title) =>
  baseTitle(title).split(' ').filter((t) => t && !noise.has(t));

function normalizeTitle(title) {
  const tokens = plain(title).split(' ').filter(Boolean);
  const season = extractSeasonNumber(title);
  const part = extractPartNumber(title);
  return {
    original: String(title ?? ''),
    normalized: tokens.join(' '),
    cleanBaseTitle: baseTitle(title),
    denoisedTitle: getSignificantTokens(title).join(' '),
    tokens,
    season,
    part,
    year: extractYear(title),
    isMain: season <= 1 && part <= 1,
  };
}

function compareTitles(a, b) {
  const x = normalizeTitle(a);
  const y = normalizeTitle(b);
  if (!x.normalized || !y.normalized) return 0;
  if (x.normalized === y.normalized) return 1;
  const left = new Set(x.denoisedTitle.split(' ').filter(Boolean));
  const right = new Set(y.denoisedTitle.split(' ').filter(Boolean));
  if (!left.size || !right.size) return 0;
  let shared = 0;
  for (const token of left) if (right.has(token)) shared++;
  let score = (2 * shared) / (left.size + right.size);
  if (Math.max(x.season, 1) !== Math.max(y.season, 1)) score *= 0.7;
  if (Math.max(x.part, 1) !== Math.max(y.part, 1)) score *= 0.85;
  return Math.min(score, 0.99);
}

function findBestMatch(target, candidates) {
  let best = '';
  let bestScore = -1;
  for (const candidate of candidates ?? []) {
    const score = compareTitles(target, candidate);
    if (score > bestScore) [best, bestScore] = [candidate, score];
  }
  return best;
}

const sanitizeQuery = (query) =>
  String(query ?? '').replace(/[|()"+\-~*]/g, ' ').replace(/\s+/g, ' ').trim();

const buildSearchQuery = (title) => getSignificantTokens(title).join(' ');

const ordinal = (n) =>
  `${n}${n % 100 > 10 && n % 100 < 14 ? 'th' : (['th', 'st', 'nd', 'rd'][n % 10] ?? 'th')}`;

const buildSeasonQuery = (title, season) =>
  season > 1
    ? `(${title} S${String(season).padStart(2, '0')} | ${title} Season ${season} | ${title} ${ordinal(season)} Season)`
    : title;

const buildPartQuery = (title, part) => {
  if (part <= 1) return title;
  const roman = Object.keys(romans).find((r) => romans[r] === part)?.toUpperCase();
  return `(${[`${title} Part ${part}`, roman && `${title} Part ${roman}`, `${title} ${ordinal(part)} Cour`].filter(Boolean).join(' | ')})`;
};

const buildAdvancedQuery = (titles) =>
  titles.length > 1 ? `(${titles.join(' | ')})` : (titles[0] ?? '');

function buildSmartSearchTitles(titles) {
  const out = new Set();
  let season = -1;
  let part = -1;
  for (const title of titles ?? []) {
    if (!title) continue;
    season = Math.max(season, extractSeasonNumber(title));
    part = Math.max(part, extractPartNumber(title));
    out.add(baseTitle(title));
    const head = String(title).split(/[:–—]| - /)[0];
    if (head.trim().length > 3) out.add(baseTitle(head));
  }
  out.delete('');
  return { titles: [...out], season, part };
}

export const scannerUtils = {
  normalizeTitle,
  extractPartNumber,
  extractSeasonNumber,
  extractYear,
  compareTitles,
  findBestMatch,
  getSignificantTokens,
  buildSearchQuery,
  buildAdvancedQuery,
  sanitizeQuery,
  buildSeasonQuery,
  buildPartQuery,
  buildSmartSearchTitles,
};

/// The fields of a release name that Seanime's parser fills in most often.
export function parseRelease(filename) {
  const name = String(filename ?? '');
  const bare = name.replace(/\.(mkv|mp4|avi|webm|ts)$/i, '');
  const group = /^\s*\[([^\]]+)\]/.exec(bare)?.[1];
  const resolution = /\b(\d{3,4}p|4k)\b/i.exec(bare)?.[1];
  const season = /\bS(\d{1,2})(?=E|\b)/i.exec(bare)?.[1] ?? /\bSeason (\d{1,2})\b/i.exec(bare)?.[1];
  const episode =
    /\bS\d{1,2}E(\d{1,4})\b/i.exec(bare)?.[1] ??
    /\s-\s(\d{1,4})(?:v\d)?\b/.exec(bare)?.[1] ??
    /\b(?:E|EP|Episode )(\d{1,4})\b/i.exec(bare)?.[1];
  const title = bare
    .replace(/\[[^\]]*\]|\([^)]*\)/g, ' ')
    .split(/\s-\s\d|\bS\d{1,2}(?:E|\b)|\bSeason \d/i)[0]
    .replace(/[._]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  return {
    file_name: name,
    title,
    formatted_title: title,
    release_group: group,
    video_resolution: resolution,
    season_number: season ? [season] : [],
    episode_number: episode ? [episode] : [],
  };
}
