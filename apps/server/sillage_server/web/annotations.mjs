/** Build a lossless, UTF-16 view of a source text without interpreting its content. */
import { validIssueRange } from './review-utils.mjs';

/**
 * Valid issues in source order. At identical ranges, preserve the engine's order.
 * An ID must identify one issue; keep its first valid occurrence if repeated.
 */
export function sortedIssues(text, issues) {
  if (typeof text !== 'string') throw new TypeError('Le texte source doit être une chaîne.');
  const seen = new Set();
  return (Array.isArray(issues) ? issues : []).filter((issue) => {
    if (!issue || typeof issue.id !== 'string' || !issue.id || seen.has(issue.id) || !validIssueRange(text, issue)) return false;
    seen.add(issue.id);
    return true;
  }).sort((left, right) => left.start - right.start || left.length - right.length);
}

/**
 * Split at annotation boundaries, retaining every exact source character.
 *
 * A text segment's issueIDs lists all ranges covering it, in stable source order.
 * An insertion is a separate zero-width segment whose issueIDs lists only the
 * insertions at that position. Its empty text must remain empty in the source;
 * a UI may display an accessible insertion indicator using a separate node.
 *
 * Sorting costs O(n log n), then the sweep costs O(n + output), including the
 * issueIDs emitted for overlapping ranges. No per-character scan of issues.
 */
export function annotationSegments(text, issues) {
  const ordered = sortedIssues(text, issues);
  const events = new Map();
  function eventAt(position) {
    if (!events.has(position)) events.set(position, { starts: [], ends: [], insertions: [] });
    return events.get(position);
  }
  eventAt(0);
  eventAt(text.length);
  for (const issue of ordered) {
    if (issue.length === 0) eventAt(issue.start).insertions.push(issue.id);
    else {
      eventAt(issue.start).starts.push(issue.id);
      eventAt(issue.start + issue.length).ends.push(issue.id);
    }
  }
  const positions = [...events.keys()].sort((left, right) => left - right);
  const active = new Set();
  const segments = [];
  let previous = 0;
  for (const position of positions) {
    if (position > previous) {
      segments.push({ start: previous, end: position, text: text.slice(previous, position), issueIDs: [...active] });
    }
    const event = events.get(position);
    // Half-open ranges: an ending range does not cover a new segment here.
    for (const id of event.ends) active.delete(id);
    for (const id of event.starts) active.add(id);
    if (event.insertions.length) segments.push({ start: position, end: position, text: '', issueIDs: [...event.insertions] });
    previous = position;
  }
  return segments;
}
