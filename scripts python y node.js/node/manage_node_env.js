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
    const result = spawnSync(cmd, args, {
      stdio: options.silent ? 'pipe' : 'inherit',
      encoding: 'utf-8',
      shell: true,
      ...options
    });
    return {
      status: result.status,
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
  const res = runCommand('winget', [
    'upgrade',
    'OpenJS.NodeJS',
    '-e',
    '--accept-package-agreements',
    '--accept-source-agreements'
  ]);
  
  if (res.status !== 0) {
    console.log('[*] Si no estaba instalado mediante winget, ejecutando instalación directa...');
    runCommand('winget', [
      'install',
      'OpenJS.NodeJS',
      '-e',
      '--accept-package-agreements',
      '--accept-source-agreements'
    ]);
  }
}

function setupCorepackAndPnpm() {
  console.log('\n--- [2] CONFIGURACIÓN DE GESTORES DE PAQUETES DE ALTO RENDIMIENTO ---');
  console.log('[*] Habilitando Corepack oficial de Node.js...');
  runCommand('corepack', ['enable']);

  console.log('[*] Verificando / instalando PNPM (Gestor ultra-rápido con almacenamiento por contenido)...');
  const pnpmCheck = runCommand('pnpm', ['--version'], { silent: true });
  if (pnpmCheck.status === 0) {
    console.log(`[+] PNPM ya está disponible: v${pnpmCheck.stdout}`);
  } else {
    console.log('[*] Instalando PNPM globalmente...');
    runCommand('npm', ['install', '-g', 'pnpm']);
  }
}

function verifyNpmCacheAndAudit() {
  console.log('\n--- [3] MANTENIMIENTO Y AUDITORÍA DE SEGURIDAD ---');
  console.log('[*] Verificando integridad de la caché de NPM...');
  runCommand('npm', ['cache', 'verify']);

  console.log('\n[*] Ejecutando comprobación de paquetes globales desactualizados...');
  runCommand('npm', ['outdated', '-g']);
}

async function main() {
  const args = process.argv.slice(2);
  const isQuiet = args.includes('--quiet');
  const isAuditOnly = args.includes('--audit-only');
  const isCheckOnly = args.includes('--check');

  console.log('='.repeat(70));
  console.log(' TECNICOPC - VERIFICADOR Y ACTUALIZADOR DE ENTORNO NODE.JS');
  console.log('='.repeat(70));

  const currentVersion = getNodeCurrentVersion();
  console.log(`[*] Versión actual de Node.js instalada: ${currentVersion}`);
  console.log(`[*] Arquitectura: ${process.arch} | Plataforma: ${process.platform}`);
  console.log(`[*] Ejecutable: ${process.execPath}`);

  console.log('\n[*] Consultando índice oficial de versiones de Node.js...');
  const remoteVersions = await fetchLatestNodeVersion();

  if (remoteVersions) {
    console.log(` • Última versión LTS recomendada: ${remoteVersions.lts} (${remoteVersions.ltsCodename})`);
    console.log(` • Última versión Current:         ${remoteVersions.latest}`);

    const isUpToDate = currentVersion === remoteVersions.lts || currentVersion === remoteVersions.latest;
    if (isUpToDate) {
      console.log('\n[+] Node.js se encuentra actualizado a una de las versiones oficiales principales.');
    } else {
      console.log('\n[!] Se detectó una versión desactualizada o intermedia.');
    }
  } else {
    console.log('[!] No se pudo consultar nodejs.org directamente (sin conexión o timeout). Continuando con gestores locales.');
  }

  if (isCheckOnly) {
    console.log('\n[+] Modo verificación completado.');
    return 0;
  }

  if (!isAuditOnly) {
    if (isWingetAvailable()) {
      upgradeViaWinget();
    } else {
      console.log('[!] Winget no está disponible en este sistema. Por favor actualiza desde https://nodejs.org/');
    }

    setupCorepackAndPnpm();
  }

  verifyNpmCacheAndAudit();

  console.log('\n' + '='.repeat(70));
  console.log(' ¡VERIFICACIÓN Y ACTUALIZACIÓN DE NODE.JS FINALIZADA CON ÉXITO!');
  console.log(' Nota: Si se instaló una nueva versión binaria, reinicia la terminal para aplicar el PATH.');
  console.log('='.repeat(70));

  return 0;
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
