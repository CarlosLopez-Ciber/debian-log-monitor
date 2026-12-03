# Guía de contribución y control de versiones

Este proyecto usa un flujo Gitflow simplificado y Conventional Commits para mantener un historial ordenado y auditable.

## Estructura de ramas

- `main`: rama estable lista para despliegue y entregas etiquetadas (`v1.0.0`).
- `develop`: rama de integración donde convergen las funcionalidades aprobadas.
- `feat/<nombre>`: nuevas funciones o módulos en `lib/`, `config/`, `bin/` o `deploy/`.
- `fix/<nombre>`: correcciones de errores detectados en pruebas o producción.
- `test/<nombre>`: pruebas automatizadas y ajustes de integración continua.
- `docs/<nombre>`: manuales, guías y mejoras de documentación.
- `chore/<nombre>`: tareas de mantenimiento, `.gitignore` y configuración del repositorio.

Los merges hacia `develop` y `main` usan `--no-ff` para conservar el contexto de cada rama en el historial.

## Convención de commits

Cada commit sigue el formato `tipo(alcance): resumen en imperativo y minúsculas`.

Ejemplos válidos:

- `feat(lib): implementar lectura incremental con deteccion de rotacion`
- `fix(report): escapar etiquetas html en lineas de muestra`
- `test(suite): agregar prueba de bloqueo concurrente con flock`
- `docs(readme): documentar codigos de salida y guia rapida`

## Reglas antes de abrir un pull request

1. Usa finales de línea LF (`\n`) en todos los archivos de texto y scripts.
2. Verifica sintaxis con `bash -n bin/*.sh lib/*.sh tests/run_tests.sh`.
3. Ejecuta `shellcheck -x bin/*.sh lib/*.sh tests/run_tests.sh` sin advertencias.
4. Ejecuta `bash tests/run_tests.sh` en Debian y confirma que todas las pruebas pasen.
5. Mantén los archivos personales, temporales y de Obsidian fuera del control de versiones respetando `.gitignore`.
