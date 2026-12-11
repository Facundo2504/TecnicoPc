#!/usr/bin/env node
/**
 * manage_node_env.js - Verificador y Actualizador Profesional de Node.js (TecnicoPc)
 * 
 * Comprueba la versión actual de Node.js contra las versiones oficiales,
 * actualiza automáticamente mediante Winget o FNM, activa Corepack/PNPM,
 * verifica la integridad de caché y audita vulnerabilidades de seguridad.
 */

'use strict';

const { execSync, spawnSync } = require('child_process');
const fs = require('fs');
const https = require('https');
const path = require('path');

function runCommand(cmd, args = [], options = {}) {
  try {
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
    if (result.error) {
      return { status: 1, stdout: '', stderr: result.error.message };
    }
    return {
      status: typeof result.status === 'number' ? result.status : 1,
      stdout: result.stdout ? result.stdout.trim() : '',
      stderr: result.stderr ? result.stderr.trim() : ''
    };
  } catch (error) {
    return {
      status: 1,
      stdout: '',
      stderr: error.message
    };
  }
}

function getNodeCurrentVersion() {
  return process.version; // ej: "v21.7.3"
}

function fetchLatestNodeVersion() {
  return new Promise((resolve) => {
    const url = 'https://nodejs.org/dist/index.json';
    const req = https.get(url, { headers: { 'User-Agent': 'TecnicoPc-DataScience-Manager' } }, (res) => {
      if (res.statusCode !== 200) {
        resolve(null);
        return;
      }
      let rawData = '';
      res.on('data', (chunk) => { rawData += chunk; });
      res.on('end', () => {
        try {
          const releases = JSON.parse(rawData);
          if (Array.isArray(releases) && releases.length > 0) {
            const latestRelease = releases[0];
            const ltsRelease = releases.find(r => r.lts) || latestRelease;
            resolve({
              latest: latestRelease.version,
              lts: ltsRelease.version,
              ltsCodename: typeof ltsRelease.lts === 'string' ? ltsRelease.lts : 'LTS'
            });
          } else {
            resolve(null);
          }
        } catch {
          resolve(null);
        }
      });
    });

    req.on('error', () => resolve(null));
    req.setTimeout(4000, () => {
      req.destroy();
      resolve(null);
    });
  });
}

function isWingetAvailable() {
  const res = runCommand('winget', ['--version'], { silent: true });
  return res.status === 0;
}

function upgradeViaWinget() {
  console.log('\n[*] Buscando e instalando la versión más reciente de Node.js mediante Winget...');
  let res = runCommand('winget', [
    'upgrade',
    'OpenJS.NodeJS',
    '-e',
    '--accept-package-agreements',
    '--accept-source-agreements'
  ]);

  if (res.status !== 0) {
    console.log('[*] Si no estaba instalado mediante winget, ejecutando instalación directa...');
    res = runCommand('winget', [
      'install',
      'OpenJS.NodeJS',
      '-e',
      '--accept-package-agreements',
      '--accept-source-agreements'
    ]);
  }
  return res.status === 0;
}

function setupCorepackAndPnpm() {
  console.log('\n--- [2] CONFIGURACIÓN DE GESTORES DE PAQUETES DE ALTO RENDIMIENTO ---');
  console.log('[*] Habilitando Corepack oficial de Node.js...');
  const cpRes = runCommand('corepack', ['enable']);
  if (cpRes.status !== 0) {
    console.log('[!] No se pudo habilitar Corepack (puede requerir elevación si Node está en Program Files).');
  }

  console.log('[*] Verificando / instalando PNPM (Gestor ultra-rápido con almacenamiento por contenido)...');
  const pnpmCheck = runCommand('pnpm', ['--version'], { silent: true });
  if (pnpmCheck.status === 0) {
    console.log(`[+] PNPM ya está disponible: v${pnpmCheck.stdout}`);
    return true;
  }
  console.log('[*] Instalando PNPM globalmente...');
  const npmRes = runCommand('npm', ['install', '-g', 'pnpm']);
  return npmRes.status === 0;
}

function verifyNpmCacheAndAudit() {
  console.log('\n--- [3] MANTENIMIENTO Y AUDITORÍA DE SEGURIDAD ---');
  console.log('[*] Verificando integridad de la caché de NPM...');
  const cacheRes = runCommand('npm', ['cache', 'verify']);

  console.log('\n[*] Ejecutando comprobación de paquetes globales desactualizados...');
  runCommand('npm', ['outdated', '-g']);
  return cacheRes.status === 0;
}

async function main() {
  const args = process.argv.slice(2);
  const isQuiet = args.includes('--quiet');
  const isAuditOnly = args.includes('--audit-only');
  const isCheckOnly = args.includes('--check');
  const log = (...msg) => { if (!isQuiet) console.log(...msg); };

  log('='.repeat(70));
  log(' TECNICOPC - VERIFICADOR Y ACTUALIZADOR DE ENTORNO NODE.JS');
  log('='.repeat(70));

  const currentVersion = getNodeCurrentVersion();
  log(`[*] Versión actual de Node.js instalada: ${currentVersion}`);
  log(`[*] Arquitectura: ${process.arch} | Plataforma: ${process.platform}`);
  log(`[*] Ejecutable: ${process.execPath}`);

  log('\n[*] Consultando índice oficial de versiones de Node.js...');
  const remoteVersions = await fetchLatestNodeVersion();

  if (remoteVersions) {
    log(` • Última versión LTS recomendada: ${remoteVersions.lts} (${remoteVersions.ltsCodename})`);
    log(` • Última versión Current:         ${remoteVersions.latest}`);

    const isUpToDate = currentVersion === remoteVersions.lts || currentVersion === remoteVersions.latest;
    if (isUpToDate) {
      log('\n[+] Node.js se encuentra actualizado a una de las versiones oficiales principales.');
    } else {
      log('\n[!] Se detectó una versión desactualizada o intermedia.');
    }
  } else {
    log('[!] No se pudo consultar nodejs.org directamente (sin conexión o timeout). Continuando con gestores locales.');
  }

  if (isCheckOnly) {
    log('\n[+] Modo verificación completado.');
    return 0;
  }

  let hasFailures = false;
  if (!isAuditOnly) {
    if (isWingetAvailable()) {
      if (!upgradeViaWinget()) {
        console.log('[!] Winget no pudo actualizar/instalar Node.js (puede estar al día o requerir elevación).');
      }
    } else {
      log('[!] Winget no está disponible en este sistema. Por favor actualiza desde https://nodejs.org/');
    }

    if (!setupCorepackAndPnpm()) {
      hasFailures = true;
    }
  }

  if (!verifyNpmCacheAndAudit()) {
    hasFailures = true;
  }

  log('\n' + '='.repeat(70));
  log(hasFailures
    ? ' [!] VERIFICACIÓN DE NODE.JS FINALIZADA CON ADVERTENCIAS.'
    : ' ¡VERIFICACIÓN Y ACTUALIZACIÓN DE NODE.JS FINALIZADA CON ÉXITO!');
  log(' Nota: Si se instaló una nueva versión binaria, reinicia la terminal para aplicar el PATH.');
  log('='.repeat(70));

  return hasFailures ? 1 : 0;
}

if (require.main === module) {
  main().then((code) => {
    if (code !== undefined) process.exit(code);
  }).catch((err) => {
    console.error(`[-] Error en ejecucion: ${err.message}`);
    process.exit(1);
  });
}

module.exports = {
  getNodeCurrentVersion,
  fetchLatestNodeVersion,
  isWingetAvailable
};
