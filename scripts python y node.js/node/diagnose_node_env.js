#!/usr/bin/env node
/**
 * diagnose_node_env.js - Diagnóstico del Motor V8 y Entorno Node.js para Procesamiento de Datos (TecnicoPc)
 * 
 * Analiza la memoria heap de V8, espacios de memoria (New, Old, Large Object Space),
 * gestores de paquetes, hilos de libuv y genera recomendaciones de configuración para ETL.
 */

'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const v8 = require('v8');
const { spawnSync } = require('child_process');

function checkTool(cmd, args = ['--version']) {
  try {
    const isWin = process.platform === 'win32';
    const winCmdShims = new Set(['npm', 'pnpm', 'yarn', 'corepack', 'npx']);
    const executable = isWin && winCmdShims.has(cmd.toLowerCase()) ? `${cmd}.cmd` : cmd;
    const finalCmd = isWin && executable.toLowerCase().endsWith('.cmd') ? 'cmd.exe' : executable;
    const finalArgs = isWin && executable.toLowerCase().endsWith('.cmd') ? ['/d', '/c', executable, ...args] : args;

    const res = spawnSync(finalCmd, finalArgs, { encoding: 'utf-8', shell: false });
    return res.status === 0 && res.stdout ? res.stdout.trim() : null;
  } catch {
    return null;
  }
}

function runNodeDiagnostic() {
  const heapStats = v8.getHeapStatistics();
  const heapSpaces = v8.getHeapSpaceStatistics();
  const memUsage = process.memoryUsage();

  const toMB = (bytes) => (bytes / (1024 * 1024)).toFixed(2);
  const toGB = (bytes) => (bytes / (1024 * 1024 * 1024)).toFixed(2);

  const tools = {
    node: process.version,
    npm: checkTool('npm'),
    pnpm: checkTool('pnpm'),
    yarn: checkTool('yarn'),
    bun: checkTool('bun'),
    winget: checkTool('winget')
  };

  const optimalSettings = {
    NODE_OPTIONS: `--max-old-space-size=${Math.min(8192, Math.floor(os.totalmem() / (1024 * 1024 * 2)))}`,
    UV_THREADPOOL_SIZE: `${Math.max(4, os.cpus().length)}`,
    NODE_ENV: 'production'
  };

  return {
    timestamp_utc: new Date().toISOString(),
    system: {
      platform: process.platform,
      arch: process.arch,
      os_release: os.release(),
      total_ram_gb: toGB(os.totalmem()),
      free_ram_gb: toGB(os.freemem()),
      cpu_model: os.cpus()[0]?.model || 'Unknown',
      cpu_cores: os.cpus().length
    },
    v8_engine: {
      v8_version: process.versions.v8,
      heap_size_limit_mb: toMB(heapStats.heap_size_limit),
      total_heap_size_mb: toMB(heapStats.total_heap_size),
      used_heap_size_mb: toMB(heapStats.used_heap_size),
      total_available_size_mb: toMB(heapStats.total_available_size),
      malloced_memory_mb: toMB(heapStats.malloced_memory),
      peak_malloced_memory_mb: toMB(heapStats.peak_malloced_memory)
    },
    process_memory_mb: {
      rss: toMB(memUsage.rss),
      heapTotal: toMB(memUsage.heapTotal),
      heapUsed: toMB(memUsage.heapUsed),
      external: toMB(memUsage.external),
      arrayBuffers: toMB(memUsage.arrayBuffers)
    },
    heap_spaces: heapSpaces.map(space => ({
      name: space.space_name,
      size_mb: toMB(space.space_size),
      used_mb: toMB(space.space_used_size),
      available_mb: toMB(space.space_available_size)
    })),
    tools,
    optimal_settings: optimalSettings
  };
}

function printReport(data) {
  console.log('='.repeat(70));
  console.log(' TECNICOPC - DIAGNÓSTICO DE MOTOR V8 Y ENTORNO NODE.JS');
  console.log('='.repeat(70));

  console.log(`[*] Sistema:     ${data.system.platform} (${data.system.arch}) | RAM Total: ${data.system.total_ram_gb} GB`);
  console.log(`[*] Procesador:  ${data.system.cpu_model} (${data.system.cpu_cores} núcleos)`);
  console.log(`[*] Versión V8:  v${data.v8_engine.v8_version}`);

  console.log('\n--- [1] GESTORES DE PAQUETES & HERRAMIENTAS ---');
  for (const [tool, ver] of Object.entries(data.tools)) {
    console.log(` • ${tool.padEnd(8)}: ${ver ? `v${ver}` : 'No detectado'}`);
  }

  console.log('\n--- [2] ESTADÍSTICAS DE MEMORIA V8 HEAP ---');
  console.log(` • Límite de Heap (Max Heap Limit): ${data.v8_engine.heap_size_limit_mb} MB`);
  console.log(` • Heap Total Asignado:            ${data.v8_engine.total_heap_size_mb} MB`);
  console.log(` • Heap Usado Actualmente:          ${data.v8_engine.used_heap_size_mb} MB`);
  console.log(` • Memoria Externa / ArrayBuffers:  ${data.process_memory_mb.arrayBuffers} MB`);

  console.log('\n--- [3] CONFIGURACIÓN ÓPTIMA PARA PROCESAMIENTO DE DATOS MASIVOS ---');
  for (const [k, v] of Object.entries(data.optimal_settings)) {
    console.log(` • set ${k}=${v}`);
  }
  console.log('\n' + '='.repeat(70));
}

function main() {
  const args = process.argv.slice(2);
  const jsonIndex = args.indexOf('--export-json');
  const exportPath = jsonIndex !== -1 && args[jsonIndex + 1] ? args[jsonIndex + 1] : null;

  const report = runNodeDiagnostic();
  printReport(report);

  if (exportPath) {
    fs.mkdirSync(path.dirname(path.resolve(exportPath)), { recursive: true });
    fs.writeFileSync(path.resolve(exportPath), JSON.stringify(report, null, 2), 'utf-8');
    console.log(`[+] Reporte exportado a: ${path.resolve(exportPath)}`);
  }
}

if (require.main === module) {
  main();
}

module.exports = { runNodeDiagnostic };
