// Summarize completed rounds, omitting the warm-up for each profile.
const text = await Bun.file(import.meta.dir + '/optimization.csv').text();
const [header, ...lines] = text
  .trim()
  .split('\n')
  .map((line) => line.split(','));
const versions = ['v2', 'before', 'after'];
for (const profile of ['empty', 'populated']) {
  const groups = versions.map((version) =>
    lines.filter(
      ([kind, name, round]) => kind === profile && name === version && Number(round) > 0,
    ),
  );
  const count = Math.min(...groups.map((group) => group.length));
  if (!count) continue;
  console.log(profile, count, 'complete rounds');
  for (const column of header.slice(3)) {
    const samples = groups.map((group) =>
      group.slice(0, count).map((row) => Number(row[header.indexOf(column)])),
    );
    const medians = samples.map((values) => {
      const sorted = values.toSorted((a, b) => a - b);
      return (sorted[Math.floor(count / 2)] + sorted[Math.floor((count - 1) / 2)]) / 2;
    });
    const change = (i: number) => (100 * (medians[2] / medians[i] - 1)).toFixed(1) + '%';
    console.log(
      column,
      ...medians.map((m) => m.toFixed(2)),
      'vs before',
      change(1),
      'vs v2',
      change(0),
      'better than before',
      samples[2].filter((value, i) => value < samples[1][i]).length,
    );
  }
}
