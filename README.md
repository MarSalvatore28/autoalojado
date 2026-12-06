# autoalojado

[![Pruebas](https://github.com/MarSalvatore28/autoalojado/actions/workflows/ci.yml/badge.svg)](https://github.com/MarSalvatore28/autoalojado/actions/workflows/ci.yml)

Scripts en bash y una guía para publicar aplicaciones Node.js en tu propio servidor: un VPS con Ubuntu 22.04 o 24.04, nginx con HTTPS, pm2, PostgreSQL en Docker, despliegues que vuelven solos al release anterior si algo sale mal y respaldos diarios de la base y de los archivos de cada app (SQLite incluido).

Es para quien tiene una app Node y quiere tenerla en un VPS de 5 a 10 USD al mes, sin depender de una plataforma que cambie precios o límites. Necesitas saber lo básico de la terminal y de SSH; lo demás está en la guía.

## Qué trae

| Script | Para qué |
|---|---|
| `preparar-servidor.sh` | Una vez por servidor: usuario de despliegue, SSH sin root ni contraseñas, ufw, fail2ban, actualizaciones de seguridad, Node LTS, pm2, nginx, certbot y Docker |
| `nueva-app.sh` | Da de alta una app: carpetas, `.env`, sitio de nginx con certificado y configuración de pm2 |
| `desplegar.sh` | Despliega una rama como release nuevo y vuelve al anterior si no pasa la prueba de salud |
| `revertir.sh` | Vuelve a mano al release anterior (o al que elijas) |
| `estado.sh` | Resumen del servidor: apps, salud, certificados, disco, respaldos, nginx y Postgres |
| `postgres/crear-base.sh` | Crea la base y el usuario de una app y deja `DATABASE_URL` en su `.env` |
| `postgres/respaldo-postgres.sh` | `pg_dump` de cada base con rotación, copia opcional con rclone y timer de systemd |
| `postgres/restaurar-postgres.sh` | Restaura un respaldo |
| `archivos/respaldo-archivos.sh` | `.tar.gz` de las carpetas compartidas de una app, con copia en caliente de cada base SQLite, rotación y timer de systemd por app |
| `archivos/restaurar-archivos.sh` | Restaura esas carpetas: detiene la app, aparta lo que había, la arranca y prueba su salud |

Todos los scripts aceptan `--ayuda` y `--simular` (muestra lo que haría sin tocar nada). Se pueden correr dos veces sin romper nada: lo que ya está hecho se salta.

Códigos de salida: `0` bien, `1` falló algo, `2` uso incorrecto o datos no válidos, `3` (solo `desplegar.sh`) el release nuevo no pasó la prueba de salud y se volvió al anterior.

## Cómo queda el servidor

```
                         internet
                            │
                 ufw: solo 22, 80 y 443
                            │
┌───────────────────────────┼─────────────────────────────────┐
│ VPS Ubuntu                ▼                                 │
│                                                             │
│   nginx :80   ──>  redirige a HTTPS (y deja pasar a certbot)│
│   nginx :443  ──>  certificados de Let's Encrypt            │
│        │                          │                         │
│   app.ejemplo.com           otra.ejemplo.com                │
│        ▼                          ▼                         │
│   pm2: teleconsulta         pm2: otra-app                   │
│   127.0.0.1:3001            127.0.0.1:3002                  │
│        │                          │                         │
│        └────────────┬─────────────┘                         │
│                     ▼                                       │
│   Docker: PostgreSQL 17 en 127.0.0.1:5432                   │
│                     │                                       │
│   timer diario ──>  /var/backups/postgres ──> rclone (opc.) │
│   timer por app ──> /var/backups/archivos ──> rclone (opc.) │
└─────────────────────────────────────────────────────────────┘
```

Cada app vive en su carpeta:

```
/srv/apps/teleconsulta/
├── app.conf                  dominio, puerto, ruta de salud y demás opciones
├── ecosystem.config.cjs      configuración de pm2
├── current -> releases/20261206153000
├── releases/
│   ├── 20261205101500/
│   └── 20261206153000/       el código de ese despliegue
│       └── .env -> ../../shared/.env
├── shared/
│   ├── .env                  variables de la app (permisos 600)
│   └── uploads/              carpetas que se conservan entre releases
├── logs/                     salida y errores de la app
├── ultimo-despliegue         repo, rama y commit del último despliegue
└── despliegues.log           historial de despliegues y reversiones
```

## Guía: de un VPS recién creado a una app con HTTPS

### 0. Antes de empezar

- Crea el VPS con Ubuntu 24.04 (o 22.04) y agrega tu llave SSH pública al crearlo. Con 1 GB de RAM alcanza para una o dos apps pequeñas; si tu app compila en el servidor (`npm run build`), mejor 2 GB.
- En el DNS de tu dominio, crea un registro `A` de `app.ejemplo.com` que apunte a la IP del VPS. Si el VPS tiene IPv6, crea también el `AAAA`. Let's Encrypt necesita que esto ya funcione.

### 1. Preparar el servidor

Entra como root (o con el usuario que te dé el proveedor, usando `sudo`) y clona este repositorio:

```bash
ssh root@IP-DEL-VPS
git clone https://github.com/MarSalvatore28/autoalojado.git /opt/autoalojado
cd /opt/autoalojado
./preparar-servidor.sh --simular                     # revisa lo que va a hacer
./preparar-servidor.sh --correo tu@correo.com --zona-horaria America/Guayaquil
```

El script crea el usuario `despliegue` sin contraseña y le copia las llaves de `/root/.ssh/authorized_keys` (o la que pases con `--llave`). Al final, antes de desactivar el ingreso como root y con contraseña, revisa que `despliegue` tenga al menos una llave y te pide confirmar. En ese momento abre **otra** terminal y prueba:

```bash
ssh despliegue@IP-DEL-VPS
```

Si entras, vuelve a la primera terminal y escribe `si`. Si no entras, responde otra cosa: SSH queda como estaba y puedes corregir la llave y volver a correr el script.

Desde aquí trabajas como `despliegue`, que puede usar `sudo` sin contraseña.

### 2. Levantar Postgres (si tu app lo usa)

```bash
cd /opt/autoalojado/postgres
sudo sh -c 'umask 077; printf "POSTGRES_PASSWORD=%s\n" "$(openssl rand -hex 32)" > .env'
sudo docker compose up -d
sudo docker compose ps          # espera a que diga (healthy)
```

### 3. Dar de alta la app

```bash
cd /opt/autoalojado
sudo ./nueva-app.sh miapp app.ejemplo.com 3001
```

Esto crea `/srv/apps/miapp`, pide el certificado a Let's Encrypt y deja nginx sirviendo `https://app.ejemplo.com` hacia el puerto 3001. Opciones útiles:

- `--script src/servidor.js` si el archivo de entrada no es `index.js`.
- `--salud /api/salud` si la ruta de salud no es `/salud`.
- `--compartir "uploads"` para carpetas que no deben perderse entre despliegues.
- `--migrar "npx prisma migrate deploy"` para correr migraciones antes de activar cada release.
- `--compilar "npm run build"` si la app necesita compilarse.
- `--subida 25m` para el tamaño máximo de una subida (por defecto 10m).

Puedes volver a correrlo con otras opciones: actualiza nginx y pm2, y nunca pisa `shared/.env`.

### 4. Variables y base de datos

```bash
sudo ./postgres/crear-base.sh miapp       # deja DATABASE_URL en shared/.env
nano /srv/apps/miapp/shared/.env          # agrega tus secretos
```

`PORT` no va en el `.env`: pm2 se lo pasa a la app con el puerto que diste en el paso 3.

### 5. Desplegar

```bash
./desplegar.sh miapp https://github.com/usuario/miapp.git main
```

Revisa que todo esté en orden:

```bash
sudo ./estado.sh
```

### 6. Respaldos automáticos

```bash
sudo ./postgres/respaldo-postgres.sh --instalar-timer
sudo systemctl start respaldo-postgres.service    # el primero, para probar
```

Si la app guarda archivos en `shared/` (subidas, una base SQLite), respáldalos también:

```bash
sudo ./archivos/respaldo-archivos.sh --instalar-timer miapp
sudo systemctl start respaldo-archivos-miapp.service
```

### Lo que tu app necesita

- Escuchar en `process.env.PORT`.
- Tener una ruta de salud (`GET /salud` por defecto) que responda 200 rápido. Si revisa la base, mejor: así un despliegue con la `DATABASE_URL` mal puesta se detecta y se revierte.
- Tener `package-lock.json` en el repositorio (`npm ci` lo exige).
- Si usa Express y le importa la IP del cliente o el protocolo, `app.set('trust proxy', 1)`: está detrás de nginx.
- Cerrar sus conexiones al recibir `SIGINT`. pm2 le da 10 segundos antes de matarla.

### Repositorios privados

Crea una llave de despliegue en el servidor y agrégala al repositorio en GitHub (Settings, Deploy keys, solo lectura):

```bash
ssh-keygen -t ed25519 -N "" -f ~/.ssh/id_ed25519      # como despliegue
cat ~/.ssh/id_ed25519.pub
./desplegar.sh miapp git@github.com:usuario/miapp.git main
```

## Desplegar y revertir

`desplegar.sh <nombre> [repo-git] [rama]` hace esto:

1. Clona la rama en `releases/<fecha-y-hora UTC>` (sin historial) y anota el commit en `REVISION`.
2. Enlaza `shared/.env` y las carpetas compartidas dentro del release.
3. Corre `npm ci --omit=dev`. Si la app tiene comando de compilación: `npm ci`, compila y luego `npm prune --omit=dev`.
4. Corre las migraciones, si hay, con las variables de `shared/.env`. Si fallan, el release se borra y la app sigue como estaba.
5. Cambia el enlace `current` al release nuevo y hace `pm2 startOrReload --update-env`.
6. Pide `http://127.0.0.1:<puerto>/salud` hasta 10 veces, cada 3 segundos, y revisa que pm2 tenga la app `online`.
7. Si la prueba falla, apunta `current` al release anterior, recarga pm2, borra el release fallido y termina con código 3.
8. Si pasa, guarda los últimos 5 releases y borra los demás (nunca el que está activo).

La segunda vez basta con `./desplegar.sh miapp`: usa el repo y la rama del último despliegue. Si se lanza un despliegue mientras corre otro de la misma app, el segundo se detiene.

Para volver atrás a mano:

```bash
./revertir.sh miapp                      # al release anterior al activo
./revertir.sh --lista miapp              # ver los releases y cuál está activo
./revertir.sh miapp 20261205101500       # a uno en particular
```

`revertir.sh` no borra releases, así que puedes ir y volver. Las migraciones no se deshacen: si un release cambió la base de forma incompatible, revertir el código no basta.

Los registros de la app están en `/srv/apps/<nombre>/logs/` y con `pm2 logs <nombre>`. pm2-logrotate los rota.

## Respaldos

`postgres/respaldo-postgres.sh` hace, para cada base del contenedor:

- `pg_dump -Fc` (formato comprimido de Postgres) en `/var/backups/postgres/<base>/<base>_AAAAMMDD-HHMMSS.dump`. El archivo se escribe primero como `.parcial` y solo se renombra si no quedó vacío y `pg_restore --list` lo puede leer.
- Un respaldo de usuarios y permisos (`pg_dumpall --globals-only`) en `globales/`.
- Rotación: se conserva el respaldo más reciente de cada uno de los últimos 7 días y el más reciente de cada una de las últimas 4 semanas. Con un respaldo diario quedan unos 10 archivos por base que cubren un mes.
- Si en `/etc/autoalojado.conf` pones `RCLONE_DESTINO=remoto:carpeta` y configuraste rclone (`sudo rclone config`), copia todo ahí. Usa `rclone copy`, no `sync`: si el disco del servidor se daña, la copia remota no se borra. Para que la copia remota no crezca sin fin, ponle una regla de vencimiento en el bucket.

El timer corre todos los días a las 03:15 (hora del servidor) con hasta 10 minutos de variación; si el servidor estaba apagado, corre al encenderse. Para otro horario: `--instalar-timer "*-*-* 02:00:00"`. Para ver cómo le fue: `journalctl -u respaldo-postgres.service`.

### Restaurar

```bash
pm2 stop miapp                                        # como despliegue
sudo ./postgres/restaurar-postgres.sh /var/backups/postgres/miapp/miapp_20261206-031500.dump
pm2 start miapp
```

Antes de restaurar se guarda una copia de cómo estaba la base en `/var/backups/postgres/antes-de-restaurar/`. La restauración corre en una sola transacción: si falla, la base queda como estaba.

En un servidor nuevo: prepara el servidor, levanta Postgres, crea la app con `nueva-app.sh`, corre `crear-base.sh` y luego restaura el `.dump`. Si necesitas los mismos usuarios con las mismas contraseñas, restaura primero el archivo de `globales/`.

Un respaldo que nunca se probó no es un respaldo. De vez en cuando restaura uno en una base de prueba:

```bash
sudo docker exec autoalojado-postgres createdb -U postgres prueba_restauracion
sudo ./postgres/restaurar-postgres.sh --sin-copia ARCHIVO.dump prueba_restauracion
sudo docker exec autoalojado-postgres dropdb -U postgres prueba_restauracion
```

## Respaldos de archivos y SQLite

Lo que una app guarda en sus carpetas compartidas (las de `nueva-app.sh --compartir "datos"`) no está en Postgres, así que `respaldo-postgres.sh` no lo cubre. Para eso está `archivos/respaldo-archivos.sh <app>`:

- Lee las carpetas de `COMPARTIDOS` en `/srv/apps/<app>/app.conf` y las guarda en `/var/backups/archivos/<app>/<app>_AAAAMMDD-HHMMSS.tar.gz` (carpeta de root con permisos 700, archivo 600). `shared/.env` no entra salvo que pidas `--con-env`.
- Cada base SQLite que encuentra (`*.db`, `*.sqlite` o `*.sqlite3` que empiecen con `SQLite format 3`) se copia con `sqlite3 <base> ".backup ..."` y la copia se revisa con `PRAGMA integrity_check`. Copiar el `.db` con tar mientras la app escribe puede dejar una base rota y, en modo WAL, sin lo último que está en el `-wal`; `.backup` saca una copia consistente con la app corriendo e incluye lo confirmado en el WAL. Los `-wal`, `-shm` y `-journal` de la base viva no se guardan.
- Si una base no se puede copiar o no pasa `integrity_check`, no se guarda el respaldo, no se borra ninguno de los anteriores y el script termina con código 1 (en el timer queda como servicio fallido en `systemctl --failed` y en `journalctl`).
- Antes de dejarlo en su lugar, revisa que el `.tar.gz` se pueda leer. Se escribe como `.parcial` y solo se renombra si está bien.
- Rotación: se conserva el más reciente de cada uno de los últimos 14 días y el más reciente de cada una de las últimas 4 semanas. Se cambia con `RESPALDOS_ARCHIVOS_DIARIOS` y `RESPALDOS_ARCHIVOS_SEMANALES` en `/etc/autoalojado.conf`; la carpeta, con `DIR_RESPALDOS_ARCHIVOS`.
- Si está puesto `RCLONE_DESTINO`, copia los respaldos de la app a `<RCLONE_DESTINO>/archivos/<app>`.

`sqlite3` lo instala `preparar-servidor.sh`; en un servidor preparado antes: `sudo apt install sqlite3`.

```bash
sudo ./archivos/respaldo-archivos.sh --simular miapp     # qué carpetas y bases encuentra
sudo ./archivos/respaldo-archivos.sh miapp               # un respaldo ahora
sudo ./archivos/respaldo-archivos.sh --lista miapp       # los respaldos que hay
sudo ./archivos/respaldo-archivos.sh --instalar-timer miapp
```

El timer es uno por app (`respaldo-archivos-<app>.timer`) y corre todos los días a las 03:45 con hasta 10 minutos de variación, media hora después del de Postgres; si el servidor estaba apagado, corre al encenderse. Para otro horario: `--instalar-timer --horario "*-*-* 04:00:00" miapp`. Para quitarlo: `--quitar-timer miapp`. Para ver cómo le fue: `journalctl -u respaldo-archivos-miapp.service`.

### Restaurar archivos

```bash
sudo ./archivos/restaurar-archivos.sh miapp                                   # el más reciente
sudo ./archivos/restaurar-archivos.sh miapp miapp_20261206-034500.tar.gz      # uno en particular
```

`restaurar-archivos.sh` primero revisa que el respaldo se pueda leer, que sea de esa app y que cada base pase `integrity_check`; si algo falla, no toca nada. Después pide confirmar (o `--si`), detiene la app en pm2, aparta cada carpeta actual como `shared/<carpeta>.antes-de-restaurar-<fecha>`, pone la del respaldo con dueño `despliegue`, arranca la app y prueba su ruta de salud. Si la app no responde, termina con código 1 y dice cómo volver a las carpetas apartadas. Con `--sin-copia` lo apartado se borra al final.

Solo toca las carpetas que vienen en el respaldo, y `shared/.env` solo si se respaldó con `--con-env`. Las carpetas apartadas no se borran solas: cuando veas que todo está bien, bórralas a mano.

## Decisiones

**Releases y un enlace que se cambia de una vez.** Cada despliegue va a su propia carpeta y `current` apunta a la activa. El enlace nuevo se crea con otro nombre y se renombra encima del viejo (`mv -T`), que en Linux es una sola operación: nunca hay un instante en que `current` no exista o apunte a un release a medio instalar. Volver atrás es cambiar el enlace otra vez, sin clonar ni instalar nada, y por eso la vuelta automática tarda segundos. Si `npm ci` o las migraciones fallan, la app ni se entera.

**Postgres solo en 127.0.0.1.** Las apps están en el mismo servidor, así que no hay razón para que el puerto 5432 se vea desde internet. Además, Docker escribe sus propias reglas de iptables y se salta ufw: un `ports: "5432:5432"` quedaría abierto al mundo aunque ufw diga lo contrario. Para entrar desde tu máquina usa un túnel: `ssh -L 5432:127.0.0.1:5432 despliegue@IP-DEL-VPS`. Cada app tiene su usuario y su base, y los demás usuarios no se pueden conectar a ella.

**pm2 reload en modo cluster.** Con `exec_mode: 'cluster'`, pm2 levanta el proceso nuevo, espera a que escuche en el puerto y recién entonces apaga el viejo; las peticiones no se cortan durante el despliegue. Funciona incluso con una sola instancia. El costo: las conexiones WebSocket abiertas en el proceso viejo se cierran y el cliente tiene que reconectarse (socket.io lo hace solo). Por defecto se usa una instancia porque con varias, una app que guarda estado en memoria (salas, sesiones) se comporta raro y necesitaría un adaptador como Redis.

**certbot con webroot y no con su plugin de nginx.** El plugin edita los archivos de nginx; con webroot certbot solo deja un archivo en `/var/www/certbot` y la configuración de nginx sigue siendo la de la plantilla. La renovación usa el mismo camino y recarga nginx.

**Bash y no Ansible.** Es un solo servidor y los scripts se leen de arriba abajo. La lógica que sí conviene probar (rellenar plantillas, validar datos, elegir qué releases y qué respaldos borrar) está separada en `lib/` y tiene pruebas.

## Seguridad

Lo que hace:

- SSH solo con llave: sin root y sin contraseñas, con fail2ban bloqueando una hora a quien falle 5 veces en 10 minutos.
- ufw cierra todo menos 22, 80 y 443. Las apps escuchan en puertos que no se ven desde afuera.
- Actualizaciones de seguridad automáticas con unattended-upgrades.
- HTTPS con Let's Encrypt, redirección desde HTTP, HSTS de un año, `X-Content-Type-Options`, `X-Frame-Options` y `Referrer-Policy`.
- Las apps corren como `despliegue`, no como root. `shared/.env` tiene permisos 600 y la carpeta de respaldos 700, de root.
- Postgres solo escucha en localhost y cada app tiene su propio usuario con contraseña aleatoria.

Lo que NO hace:

- No reemplaza un monitoreo externo. `estado.sh` te dice cómo está el servidor cuando lo corres, pero si el servidor se cae nadie te avisa. Usa un servicio que pida tu `/salud` desde afuera cada pocos minutos.
- No reinicia el servidor después de actualizar el kernel. Revisa de vez en cuando si existe `/var/run/reboot-required`.
- No cifra los respaldos. Si los copias con rclone a un tercero, usa un remoto `crypt` de rclone o un bucket privado con cifrado.
- No pone `Content-Security-Policy` ni `Permissions-Policy`: dependen de cada app (por ejemplo, una videollamada necesita cámara y micrófono). Ponlos desde la app, por ejemplo con helmet.
- No limita la tasa de peticiones en nginx ni protege contra ataques de denegación de servicio.
- El usuario `despliegue` tiene `sudo` sin contraseña: quien tenga su llave privada tiene el servidor. Protege esa llave con una frase.
- No revisa las dependencias de tus apps. Corre `npm audit` en tu máquina.

## Ejemplo completo: teleconsulta

[teleconsulta](https://github.com/MarSalvatore28/teleconsulta) es otra app Node con WebSocket que estoy haciendo en paralelo. Escucha en `PORT` y tiene `GET /salud`, que es justo lo que estos scripts esperan. Así se publica en `app.ejemplo.com` en un VPS ya preparado (pasos 1 y 2 de la guía).

En el DNS, `app.ejemplo.com` apunta a la IP del VPS. Luego, en el servidor como `despliegue`:

```bash
cd /opt/autoalojado
sudo ./nueva-app.sh teleconsulta app.ejemplo.com 3001 --script src/index.js
```

```
==> Revisiones
    ok el puerto 3001 y el dominio app.ejemplo.com están libres

==> Carpetas en /srv/apps/teleconsulta
    escrito: /srv/apps/teleconsulta/shared/.env
    escrito: /srv/apps/teleconsulta/app.conf
    escrito: /srv/apps/teleconsulta/ecosystem.config.cjs

==> nginx
    ...
==> Certificado de Let's Encrypt para app.ejemplo.com
    ...
==> Listo
    La app teleconsulta responderá en https://app.ejemplo.com cuando la despliegues.
```

El archivo de entrada de teleconsulta es `src/index.js`, por eso va `--script`. No usa base de datos, así que no hace falta `crear-base.sh`; solo revisar las variables:

```bash
nano /srv/apps/teleconsulta/shared/.env
```

Primer despliegue:

```bash
./desplegar.sh teleconsulta https://github.com/MarSalvatore28/teleconsulta.git main
```

```
==> Release 20261206153000: https://github.com/MarSalvatore28/teleconsulta.git (main)
    ok commit 3f2a9c1
==> Archivos compartidos
==> Dependencias
    ...
==> Activar 20261206153000
==> Prueba de salud
    salud ok en el intento 2: http://127.0.0.1:3001/salud
    ok teleconsulta responde con el release 20261206153000
==> Limpieza de releases viejos
    ok no sobra ninguno
==> Listo
    teleconsulta corre el release 20261206153000 (commit 3f2a9c1).
```

Para el WebSocket no hay que configurar nada más: el sitio de nginx ya pasa los encabezados `Upgrade` y `Connection` y deja las conexiones abiertas hasta una hora sin tráfico. Para probarlo desde tu máquina (teleconsulta escucha el socket en `/ws`):

```bash
npx wscat -c wss://app.ejemplo.com/ws
```

En los siguientes despliegues basta con:

```bash
./desplegar.sh teleconsulta
```

Si un despliegue rompe `/salud`, se ve así y la app sigue con el release anterior:

```
==> Prueba de salud
error: el release 20261207094500 no pasó la prueba de salud en /salud
==> Volviendo a 20261206153000
    salud ok en el intento 1: http://127.0.0.1:3001/salud
    ok la app volvió a 20261206153000 y responde
```

## Pruebas

Las pruebas usan [bats-core](https://github.com/bats-core/bats-core), incluido como submódulo:

```bash
git clone --recursive https://github.com/MarSalvatore28/autoalojado.git
cd autoalojado
test/bats/bin/bats test/
```

Cubren el relleno de plantillas (que no quede ningún `{{marcador}}`), las validaciones, qué releases se borran (los 5 más nuevos y nunca el activo), la rotación de respaldos, el respaldo y la restauración de archivos con bases SQLite de verdad (en modo WAL, con un escritor abierto y con una base dañada), que `--simular` no escriba nada ni llame a comandos que cambien el sistema, y los flujos de `nueva-app.sh`, `desplegar.sh` y `revertir.sh` sobre un servidor de mentira: una carpeta que hace de `/` y versiones falsas de git, npm, pm2, curl, nginx, certbot y systemctl.

En GitHub Actions, además, corren `shellcheck` sobre todos los `.sh`, `nginx -t` con las plantillas rellenas dentro de un contenedor `nginx:stable` (con certificados autofirmados) y `docker compose config` sobre el compose de Postgres.

En Windows con Git Bash corren casi todas; las de despliegue se saltan porque necesitan enlaces simbólicos reales. Las de archivos necesitan `sqlite3` instalado; si no está, se saltan.

## Estructura

```
preparar-servidor.sh      preparación del servidor
nueva-app.sh              alta de una app
desplegar.sh              despliegue con vuelta atrás automática
revertir.sh               vuelta atrás manual
estado.sh                 resumen del servidor
lib/comun.sh              mensajes, simulación, archivos, pm2 y datos de las apps
lib/plantillas.sh         relleno de plantillas
lib/validar.sh            validación de nombres, dominios, puertos, llaves SSH...
lib/rotacion.sh           qué releases y qué respaldos borrar
lib/config.sh             lectura de archivos CLAVE=valor
plantillas/               nginx, pm2, .env, systemd, SSH, fail2ban y configuración
postgres/                 docker-compose.yml y scripts de base, respaldo y restauración
archivos/                 respaldo y restauración de las carpetas compartidas y SQLite
test/                     pruebas con bats (bats-core en test/bats)
.github/workflows/ci.yml  shellcheck, bats, nginx -t y docker compose config
```

## Licencia

MIT © 2026 Marlo Valle. Ver [LICENSE](LICENSE).
