const perf = require('../windows/scripts/perf-history.cjs');
module.exports = perf;
if (require.main === module) {
  try { perf.main(process.argv.slice(2)); }
  catch (error) { console.error(error.message); process.exitCode = 1; }
}
