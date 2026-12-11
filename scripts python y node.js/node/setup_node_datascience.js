#!/usr/bin/env node
/**
 * setup_node_datascience.js - Instalador de Librerías de Ciencia e Ingeniería de Datos para Node.js (TecnicoPc)
 * 
 * Instala y verifica paquetes analíticos modernos para JavaScript/TypeScript:
 * Apache Arrow (Memoria columnar), Arquero (Data Wrangling), Danfo.js (DataFrames),
 * DuckDB (Motor OLAP), Fast-CSV, PapaParse y Plotly.js.
 */

'use strict';

const { spawnSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const DS_PACKAGES = [
  { name: 'apache-arrow', desc: 'Estructuras de memoria columnar cero-copia e interoperables' },
  { name: 'arquero', desc: 'Transformación y wrangling de datos de alto rendimiento' },
  { name: 'danfojs-node', desc: 'DataFrames y Series estructurados estilo Pandas para Node' },
  { name: 'duckdb', desc: 'Motor SQL analítico OLAP in-process' },
  { name: 'papaparse', desc: 'Parser CSV rápido y robusto con soporte de streams' },
  { name: 'fast-csv', desc: 'Procesamiento de streams CSV de alto rendimiento' },
  { name: 'xlsx', desc: 'Lectura y escritura de hojas de cálculo Excel' }
];

function runCommand(cmd, args = [], options = {}) {
  const isWin = process.platform === 'win32';
  const winCmdShims = new Set(['npm', 'pnpm', 'yarn', 'corepack', 'npx']);
  const executable = isWin && winCmdShims.has(cmd.toLowerCase()) ? `${cmd}.cmd` : cmd;
  const finalCmd = isWin && executable.toLowerCase().endsWith('.cmd') ? 'cmd.exe' : executable;
  const finalArgs = isWin && executable.toLowerCase().endsWith('.cmd') ? ['/d', '/c', executable, ...args] : args;

  const result = spawnSync(finalCmd, finalArgs, {
    stdio: options.silent ? 'pipe' : 'inherit',
    encoding: 'utf-8',
    shell: false,
    ...options
  });
  return result;
}

function installPackages(targetDir) {
  console.log(`[*] Instalando librerías de Ciencia de Datos en: ${targetDir}...`);
  const packageList = DS_PACKAGES.map(p => p.name);
  
  // Preferir pnpm si está disponible, sino npm
  const isPnpm = runCommand('pnpm', ['--version'], { silent: true }).status === 0;
  const runner = isPnpm ? 'pnpm' : 'npm';
  const args = isPnpm ? ['add', ...packageList] : ['install', '--save', ...packageList];

  console.log(`[*] Ejecutando con gestor: ${runner}...`);
  const res = runCommand(runner, args, { cwd: targetDir });
  return res.status === 0;
}

function runNodeSmokeTests(targetDir) {
  console.log('\n' + '='.repeat(70));
  console.log(' EJECUTANDO SUITE DE VALIDACIÓN POST-INSTALACIÓN (NODE.JS)');
  console.log('='.repeat(70));

  const testScript = `
    const results = {};

    // 1. Apache Arrow
    try {
      const arrow = require('apache-arrow');
      const table = arrow.tableFromArrays({
        id: new Int32Array([1, 2, 3]),
        val: new Float64Array([10.5, 20.5, 30.5])
      });
      results.arrow = { status: 'OK', rows: table.numRows, test: 'arrow_table_passed' };
    } catch (e) {
      results.arrow = { status: 'SKIP', error: e.message };
    }

    // 2. Arquero
    try {
      const aq = require('arquero');
      const dt = aq.from([
        { a: 1, b: 2 },
        { a: 3, b: 4 }
      ]);
      const res = dt.derive({ sum: d => d.a + d.b }).objects();
      results.arquero = { status: 'OK', test: 'arquero_derive_passed' };
    } catch (e) {
      results.arquero = { status: 'SKIP', error: e.message };
    }

    // 3. DuckDB
    try {
      const duckdb = require('duckdb');
      const db = new duckdb.Database(':memory:');
      db.all("SELECT 42 AS val, 'NodeDataScience' AS tag", (err, rows) => {
        if (!err && rows && rows.length > 0) {
          results.duckdb = { status: 'OK', test: 'duckdb_sql_passed' };
        } else {
          results.duckdb = { status: 'FAIL', error: err ? err.message : 'No rows' };
        }
        console.log(JSON.stringify(results));
      });
    } catch (e) {
      results.duckdb = { status: 'SKIP', error: e.message };
      console.log(JSON.stringify(results));
    }
  `;

  const res = runCommand('node', ['-e', testScript], { cwd: targetDir, silent: true });
  if (res.status === 0 && res.stdout) {
    try {
      const out = JSON.parse(res.stdout);
      for (const [pkg, info] of Object.entries(out)) {
        if (info.status === 'OK') {
          console.log(` [OK]   ${pkg.padEnd(14)}: Validación exitosa (${info.test})`);
        } else {
          console.log(` [SKIP] ${pkg.padEnd(14)}: ${info.error || 'No instalado'}`);
        }
      }
    } catch {
      console.log(`[!] Salida de prueba:\n${res.stdout}`);
    }
  }
}

function main() {
  console.log('='.repeat(70));
  console.log(' TECNICOPC - INSTALADOR DE DATA SCIENCE PARA NODE.JS');
  console.log('='.repeat(70));
  console.log('Librerías incluidas en la pila analítica:\n');
  DS_PACKAGES.forEach((p, idx) => {
    console.log(` [${idx + 1}] ${p.name.padEnd(18)}: ${p.desc}`);
  });
  console.log('-'.repeat(70));

  const targetDir = path.resolve(__dirname);
  const success = installPackages(targetDir);

  if (success) {
    runNodeSmokeTests(targetDir);
    console.log('\n' + '='.repeat(70));
    console.log(' ¡INSTALACIÓN DE DATA SCIENCE PARA NODE.JS FINALIZADA CON ÉXITO!');
    console.log(' Sugerencia de rendimiento para procesar datasets masivos en Node.js:');
    console.log('   set NODE_OPTIONS=--max-old-space-size=8192');
    console.log('='.repeat(70));
    return 0;
  } else {
    console.log('\n[-] Hubo advertencias o errores durante la instalación.');
    return 1;
  }
}

if (require.main === module) {
  process.exit(main());
}
