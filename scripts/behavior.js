#!/usr/bin/env node
// Reads docs/behavior.md. Usage:
//   node scripts/behavior.js area            list the area names
//   node scripts/behavior.js area <name>     print one area's lines
'use strict';

const fs = require('fs');
const path = require('path');

const file = path.join(__dirname, '..', 'docs', 'behavior.md');

function parse(text) {
  const areas = [];
  for (const line of text.split('\n')) {
    const m = /^## (.+?)\s*$/.exec(line);
    if (m) areas.push({ name: m[1], lines: [] });
    else if (areas.length && line.trim() !== '') areas[areas.length - 1].lines.push(line);
  }
  return areas;
}

function main(argv) {
  if (argv[0] !== 'area') {
    console.error('usage: behavior.js area [name]');
    return 2;
  }
  const areas = parse(fs.readFileSync(file, 'utf8'));
  const names = areas.map((a) => a.name);
  if (argv.length === 1) {
    console.log(names.join('\n'));
    return 0;
  }
  const wanted = argv.slice(1).join(' ').toLowerCase();
  const area = areas.find((a) => a.name.toLowerCase() === wanted);
  if (!area) {
    console.error(`unknown area "${argv.slice(1).join(' ')}". valid areas:\n${names.join('\n')}`);
    return 1;
  }
  console.log(area.lines.join('\n'));
  return 0;
}

process.exitCode = main(process.argv.slice(2));
