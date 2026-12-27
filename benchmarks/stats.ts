// Run with bun benchmarks/stats.ts after collecting all three CSV files.
const versions = ['v2', 'desktop', 'v3'];
const columns = ['window', 'first two seconds CPU', 'idle CPU', 'footprint', 'resident'];
const median = (xs: number[]) =>
  (xs[Math.floor(xs.length / 2)] + xs[Math.floor((xs.length - 1) / 2)]) / 2;
const rows = await Promise.all(
  versions.map(async (name) => {
    const text = await Bun.file(import.meta.dir + '/' + name + '.csv').text();
    return text
      .trim()
      .split('\n')
      .slice(2)
      .map((line) => line.split(',').map(Number));
  }),
);
for (const [index, column] of columns.entries()) {
  console.log(column);
  const medians = rows.map((runs, i) => {
    const values = runs.map((row) => row[index + 1]).sort((a, b) => a - b);
    console.log(
      versions[i],
      values.length,
      'samples',
      'median',
      median(values),
      'range',
      values[0],
      values.at(-1),
    );
    return median(values);
  });
  for (const i of [0, 1]) {
    console.log('v3 vs', versions[i], (100 * (medians[2] / medians[i] - 1)).toFixed(1) + '%');
  }
}
