// Configuración de pm2 para {{NOMBRE}}. La genera nueva-app.sh desde
// plantillas/ecosystem.config.cjs; si la editas a mano, se vuelve a escribir
// la próxima vez que corras nueva-app.sh para esta app.
'use strict';

const fs = require('fs');

// Lee shared/.env para pasarle las variables a la app aunque no use dotenv.
// pm2 vuelve a leer este archivo en cada despliegue (reload --update-env).
function leerEnv(ruta) {
  const variables = {};
  if (!fs.existsSync(ruta)) return variables;
  for (const linea of fs.readFileSync(ruta, 'utf8').split(/\r?\n/)) {
    const m = linea.match(/^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/);
    if (!m) continue;
    let valor = m[2];
    if (/^(["']).*\1$/.test(valor)) valor = valor.slice(1, -1);
    variables[m[1]] = valor;
  }
  return variables;
}

module.exports = {
  apps: [
    {
      name: '{{NOMBRE}}',
      cwd: '{{DIR_APP}}/current',
      script: '{{SCRIPT}}',
      // En modo cluster pm2 reload levanta el proceso nuevo antes de apagar el
      // viejo, así que la app no deja de responder durante el despliegue.
      exec_mode: 'cluster',
      instances: {{INSTANCIAS}},
      env: {
        NODE_ENV: 'production',
        ...leerEnv('{{DIR_APP}}/shared/.env'),
        PORT: '{{PUERTO}}',
      },
      listen_timeout: 15000,
      kill_timeout: 10000,
      max_memory_restart: '{{MEMORIA_MAXIMA}}',
      out_file: '{{DIR_APP}}/logs/salida.log',
      error_file: '{{DIR_APP}}/logs/errores.log',
      merge_logs: true,
      time: true,
    },
  ],
};
