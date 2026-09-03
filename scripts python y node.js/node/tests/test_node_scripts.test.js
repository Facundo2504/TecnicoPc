/**
 * test_node_scripts.test.js - Pruebas unitarias para scripts de Node.js
 */

'use strict';

const assert = require('assert');
const path = require('path');
const { getNodeCurrentVersion, isWingetAvailable } = require('../manage_node_env');
const { runNodeDiagnostic } = require('../diagnose_node_env');
const { generateSyntheticData, benchmarkMapReduce, benchmarkTypedArrays } = require('../benchmark_node_data');

console.log('--- EJECUTANDO PRUEBAS UNITARIAS DE NODE.JS ---');

// 1. Test Node version detection
const ver = getNodeCurrentVersion();
assert.ok(typeof ver === 'string' && ver.startsWith('v'), 'Versión de Node debe iniciar con v');
console.log(' [OK] Test: getNodeCurrentVersion');

// 2. Test Winget check
const winget = isWingetAvailable();
assert.ok(typeof winget === 'boolean', 'isWingetAvailable debe retornar boolean');
console.log(' [OK] Test: isWingetAvailable');

// 3. Test Diagnostic structure
const diag = runNodeDiagnostic();
assert.ok(diag.system && diag.v8_engine && diag.tools, 'Diagnostico debe incluir system, v8_engine y tools');
assert.ok(Number(diag.v8_engine.heap_size_limit_mb) > 0, 'Heap size limit debe ser positivo');
console.log(' [OK] Test: runNodeDiagnostic');

// 4. Test Benchmark generation & compute
const data = generateSyntheticData(100);
assert.strictEqual(data.length, 100, 'Debe generar 100 items');
const mr = benchmarkMapReduce(data);
assert.ok(mr.throughputRowsSec > 0, 'Throughput debe ser positivo');
const ta = benchmarkTypedArrays(100);
assert.ok(ta.throughputOpsSec > 0, 'TypedArray throughput debe ser positivo');
console.log(' [OK] Test: benchmark computation');

console.log('\nTODAS LAS PRUEBAS DE NODE.JS PASARON SATISFACTORIAMENTE (4/4).');
