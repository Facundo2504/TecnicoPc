#!/usr/bin/env node
/**
 * benchmark_node_data.js - Benchmark de Rendimiento de Procesamiento de Datos en Node.js (TecnicoPc)
 * 
 * Evalúa velocidad de cómputo en memoria, transformación Map-Reduce,
 * buffers binarios TypedArray y serialización JSON sobre streams masivos.
 */

'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');

function formatNumber(num) {
  return num.toString().replace(/\B(?=(\d{3})+(?!\d))/g, ',');
}

function generateSyntheticData(count) {
  const categories = ['TECH', 'FINANCE', 'HEALTH', 'RETAIL', 'ENERGY', 'TELECOM'];
  const regions = ['NORTH', 'SOUTH', 'EAST', 'WEST', 'CENTRAL'];
  const items = new Array(count);

  for (let i = 0; i < count; i++) {
    items[i] = {
      id: i,
      category: categories[i % categories.length],
      region: regions[i % regions.length],
      amount: (i * 1.37) % 5000 + 10.0,
      quantity: (i % 100) + 1
    };
  }
  return items;
}

function benchmarkMapReduce(items) {
  const t0 = process.hrtime.bigint();
  const summary = {};

  for (let i = 0; i < items.length; i++) {
    const item = items[i];
    if (item.amount > 2500.0 && item.category === 'TECH') {
      const key = `${item.category}_${item.region}`;
      if (!summary[key]) {
        summary[key] = { totalAmount: 0, count: 0, totalQty: 0 };
      }
      summary[key].totalAmount += item.amount;
      summary[key].count += 1;
      summary[key].totalQty += item.quantity;
    }
  }

  const t1 = process.hrtime.bigint();
  const durationSec = Number(t1 - t0) / 1e9;
  return {
    durationSec: durationSec.toFixed(4),
    throughputRowsSec: Math.floor(items.length / durationSec),
    summaryKeys: Object.keys(summary).length
  };
}

function benchmarkTypedArrays(count) {
  const t0 = process.hrtime.bigint();

  const amounts = new Float64Array(count);
  const quantities = new Int32Array(count);

  for (let i = 0; i < count; i++) {
    amounts[i] = (i * 1.37) % 5000 + 10.0;
    quantities[i] = (i % 100) + 1;
  }

  let total = 0;
  for (let i = 0; i < count; i++) {
    total += amounts[i] * quantities[i];
  }

  const t1 = process.hrtime.bigint();
  const durationSec = Number(t1 - t0) / 1e9;

  return {
    durationSec: durationSec.toFixed(4),
    throughputOpsSec: Math.floor(count / durationSec),
    totalComputed: total.toFixed(2)
  };
}

function benchmarkJsonSerialization(items) {
  const t0 = process.hrtime.bigint();
  const jsonStr = JSON.stringify(items);
  const t1 = process.hrtime.bigint();
  JSON.parse(jsonStr);
  const t2 = process.hrtime.bigint();

  const stringifySec = Number(t1 - t0) / 1e9;
  const parseSec = Number(t2 - t1) / 1e9;
  const sizeMB = (Buffer.byteLength(jsonStr, 'utf8') / (1024 * 1024)).toFixed(2);

  return {
    sizeMB,
    stringifySec: stringifySec.toFixed(4),
    parseSec: parseSec.toFixed(4),
    throughputMBs: (sizeMB / (stringifySec + parseSec)).toFixed(2)
  };
}

function main() {
  const args = process.argv.slice(2);
  let count = 500000;
  if (args.includes('--quick')) {
    count = 200000;
  } else if (args.includes('--full')) {
    count = 1500000;
  }
  const rowsIdx = args.indexOf('--rows');
  if (rowsIdx !== -1 && args[rowsIdx + 1]) {
    const parsedRows = parseInt(args[rowsIdx + 1], 10);
    if (!Number.isNaN(parsedRows) && parsedRows > 0) {
      count = parsedRows;
    }
  }
  const jsonIdx = args.indexOf('--export-json');
  const exportPath = jsonIdx !== -1 && args[jsonIdx + 1] ? args[jsonIdx + 1] : null;

  console.log('='.repeat(75));
  console.log(' TECNICOPC - BENCHMARK DE PROCESAMIENTO DE DATOS EN NODE.JS');
  console.log('='.repeat(75));
  console.log(`[*] Generando ${formatNumber(count)} registros sintéticos en memoria...`);

  const memBefore = process.memoryUsage().heapUsed / (1024 * 1024);
  const items = generateSyntheticData(count);
  const memAfter = process.memoryUsage().heapUsed / (1024 * 1024);
  console.log(`[+] Dataset generado. Memoria Heap: +${(memAfter - memBefore).toFixed(2)} MB\n`);

  console.log('[*] [1] Ejecutando Benchmark de Agregación & Filtrado Map-Reduce...');
  const mr = benchmarkMapReduce(items);
  console.log(`    -> Tiempo: ${mr.durationSec}s | Throughput: ${formatNumber(mr.throughputRowsSec)} filas/seg`);

  console.log('\n[*] [2] Ejecutando Benchmark de Memoria Binaria Directa (TypedArray Float64/Int32)...');
  const ta = benchmarkTypedArrays(count);
  console.log(`    -> Tiempo: ${ta.durationSec}s | Throughput: ${formatNumber(ta.throughputOpsSec)} ops/seg`);

  console.log('\n[*] [3] Ejecutando Benchmark de Serialización / Deserialización JSON...');
  const js = benchmarkJsonSerialization(items);
  console.log(`    -> Tamaño JSON: ${js.sizeMB} MB | Stringify: ${js.stringifySec}s | Parse: ${js.parseSec}s`);
  console.log(`    -> Throughput Global: ${js.throughputMBs} MB/s`);

  if (exportPath) {
    const resolvedOut = path.resolve(exportPath);
    const outDir = path.dirname(resolvedOut);
    fs.mkdirSync(outDir, { recursive: true });
    const parsedPath = path.parse(resolvedOut);
    const nodeOut = path.join(outDir, `${parsedPath.name}.node${parsedPath.ext || '.json'}`);
    fs.writeFileSync(nodeOut, JSON.stringify({
      timestamp_utc: new Date().toISOString(),
      num_rows: count,
      map_reduce: mr,
      typed_arrays: ta,
      json_serialization: js
    }, null, 2), 'utf-8');
    console.log(`\n[+] Reporte Node.js exportado a: ${nodeOut}`);
  }

  console.log('\n' + '='.repeat(75));
  console.log(' RESUMEN: Node.js V8 demostró alta capacidad de throughput para streams de datos.');
  console.log('='.repeat(75));
}

if (require.main === module) {
  main();
}

module.exports = {
  generateSyntheticData,
  benchmarkMapReduce,
  benchmarkTypedArrays
};
