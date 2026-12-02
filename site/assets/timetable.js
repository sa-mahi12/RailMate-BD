// Public official-timetable page.
//
// Reads the read-only dataset published next to this file, renders it with
// plain DOM (textContent only - the data is text, never HTML), and keeps every
// rule in `timetable_logic.mjs` so the Flutter app and this page cannot drift.
// No Supabase, no service key, no writes.

import {
  WEEKDAYS,
  coverageLine,
  durationLabel,
  filterTrains,
  formatDate,
  isOvernight,
  stationName,
  stationOptions,
} from './timetable_logic.mjs';

const status = document.getElementById('status');
const provenance = document.getElementById('provenance');
const trainsRoot = document.getElementById('trains');
const countLine = document.getElementById('count');
const fromSelect = document.getElementById('from');
const toSelect = document.getElementById('to');
const weekdaySelect = document.getElementById('weekday');
const textInput = document.getElementById('text');
const phasedInput = document.getElementById('phased');

let dataset = null;

function showStatus(message) {
  status.textContent = message;
  status.hidden = !message;
}

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

function fillSelect(select, entries, placeholder) {
  const first = el('option', null, placeholder);
  first.value = '';
  select.append(first);
  for (const entry of entries) {
    const option = el('option', null, entry.label);
    option.value = entry.value;
    select.append(option);
  }
}

function renderBanner(data) {
  provenance.textContent = '';
  const title = el(
    'h2',
    null,
    `Timetable No. ${data.timetable_number} · effective ${formatDate(data.effective_from)}`,
  );
  const coverage = el('p', 'timetable-meta', coverageLine(data));
  const checked = el(
    'p',
    'timetable-meta',
    `Last checked ${formatDate(data.last_verified)} · rows transcribed from the published PDFs`,
  );
  // The page header already carries the long "not live running status" notice,
  // so the banner repeats only what the cards do not: coverage and the two
  // standing gaps. Intermediate stops are not published for these services, and
  // saying it once here is honest without printing it on all 126 cards.
  const stops = el(
    'p',
    'timetable-meta',
    'Each service is listed by its published origin and destination only; intermediate stops are not published.',
  );
  provenance.append(title, coverage, checked, stops);
  if (Array.isArray(data.coverage?.not_imported) && data.coverage.not_imported.length) {
    const gapText = data.coverage.not_imported
      .map((gap) => `${gap.section} (pages ${gap.pages})`)
      .join('; ');
    provenance.append(
      el('p', 'timetable-meta', `Not imported yet, and not guessed: ${gapText}.`),
    );
  }
}

function renderTrain(data, train) {
  const card = el('article', 'timetable-card');
  const head = el('div', 'timetable-card-head');
  head.append(
    el('span', 'timetable-number', train.train_number),
    el('span', 'timetable-name', train.name_en || train.name_bn || train.train_number),
  );
  if (train.name_bn && train.name_en) {
    head.append(el('span', 'timetable-name-bn', train.name_bn));
  }
  if (train.operational_status !== 'published') {
    head.append(el('span', 'timetable-chip', 'Phased'));
  }
  if (train.service_class === 'international') {
    head.append(el('span', 'timetable-chip', 'International'));
  }
  card.append(head);

  const times = el('div', 'timetable-times');
  const origin = el('div');
  origin.append(
    el('strong', null, train.origin.departure),
    el('span', 'timetable-station', stationName(data, train.origin.station)),
  );
  const destination = el('div', 'timetable-arrival');
  destination.append(
    el('strong', null, train.destination.arrival),
    el('span', 'timetable-station', stationName(data, train.destination.station)),
  );
  if (isOvernight(train)) {
    destination.append(el('span', 'timetable-chip', 'next day (inferred)'));
  }
  times.append(origin, el('span', 'timetable-arrow', '→'), destination);
  card.append(times);

  // One meta line instead of five chips: only the values that actually differ
  // per service, plus the provenance the page promises. The constant
  // "intermediate stops not published" fact is stated once in the banner note
  // and again at the bottom of the page, not on all 126 cards.
  const offDays = train.off_days ?? [];
  const facts = [
    offDays.length
      ? `Weekly off: ${offDays.join(', ')}`
      : 'No weekly off day published',
    durationLabel(train),
    train.zone === 'eastern' ? 'Eastern Zone' : 'Western Zone',
    `${train.source.document === 'eastern' ? 'Eastern' : 'Western'} PDF p${train.source.page} r${train.source.serial}`,
  ];
  if (train.stops && train.stops.length > 0) {
    facts.push(`${train.stops.length} stops`);
  }
  card.append(el('p', 'timetable-facts', facts.join(' · ')));
  return card;
}

function render() {
  if (!dataset) return;
  const results = filterTrains(dataset, {
    from: fromSelect.value,
    to: toSelect.value,
    weekday: weekdaySelect.value,
    text: textInput.value,
    includePhased: phasedInput.checked,
  });
  trainsRoot.textContent = '';
  countLine.textContent =
    results.length === 1 ? '1 service' : `${results.length} services`;

  if (results.length === 0) {
    const empty = el('div', 'status');
    empty.append(
      el('strong', null, 'No published service matches'),
      el(
        'span',
        null,
        'The published summary lists each service by its origin and destination only. Try the exact endpoints or clear the filters.',
      ),
    );
    trainsRoot.append(empty);
    return;
  }

  const fragment = document.createDocumentFragment();
  for (const train of results) {
    fragment.append(renderTrain(dataset, train));
  }
  trainsRoot.append(fragment);
}

async function boot() {
  try {
    const response = await fetch('data/official-timetable.json', { cache: 'no-cache' });
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    dataset = await response.json();
  } catch (error) {
    showStatus(
      `The published dataset could not be loaded (${error.message}). This page never falls back to invented rows.`,
    );
    return;
  }

  renderBanner(dataset);
  const stations = stationOptions(dataset).map((station) => ({
    value: station.id,
    label: `${station.name_en} (${station.id})`,
  }));
  fillSelect(fromSelect, stations, 'Any');
  fillSelect(toSelect, stations, 'Any');
  fillSelect(
    weekdaySelect,
    WEEKDAYS.map((day) => ({
      value: day,
      label: day[0].toUpperCase() + day.slice(1),
    })),
    'Any day',
  );
  render();
}

for (const control of [fromSelect, toSelect, weekdaySelect, phasedInput]) {
  control.addEventListener('change', render);
}
textInput.addEventListener('input', render);

boot();
