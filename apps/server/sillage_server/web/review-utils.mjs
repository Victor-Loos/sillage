/** Utilities share the server's UTF-16 range convention: JS string offsets already use UTF-16. */
export function parseLines(value) {
  return [...new Set(value.split(/\r?\n/u).map((line) => line.trim()).filter(Boolean))];
}
export function countWords(value) {
  return (value.match(/[\p{L}\p{N}]+(?:[’'\-][\p{L}\p{N}]+)*/gu) || []).length;
}
export function isScalarBoundary(text, index) {
  if (!Number.isInteger(index) || index < 0 || index > text.length) return false;
  if (index === 0 || index === text.length) return true;
  const left = text.charCodeAt(index - 1), right = text.charCodeAt(index);
  return !(left >= 0xd800 && left <= 0xdbff && right >= 0xdc00 && right <= 0xdfff);
}
export function validIssueRange(text, issue) {
  return issue && Number.isInteger(issue.start) && Number.isInteger(issue.length) && issue.length >= 0 &&
    isScalarBoundary(text, issue.start) && isScalarBoundary(text, issue.start + issue.length) &&
    (typeof issue.original !== 'string' || text.slice(issue.start, issue.start + issue.length) === issue.original);
}
export function filterIssues(issues, category = 'all', severity = 'all') {
  return issues.filter((issue) => (category === 'all' || issue.category === category) &&
    (severity === 'all' || issue.severity === severity));
}
export function errorMessage(payload, fallback) {
  if (typeof payload?.error?.message === 'string') return payload.error.message;
  if (typeof payload?.detail === 'string') return payload.detail;
  return fallback;
}
export function safeExternalURL(value) {
  try {
    const url = new URL(value);
    return ['https:', 'http:'].includes(url.protocol) ? url.href : null;
  } catch { return null; }
}
