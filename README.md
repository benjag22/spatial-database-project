# Proyecto de bases de datos espaciales

## Ejecución

```bash
docker compose up -d                 # 1. levanta PostGIS
uv sync                              # 2. dependencias de Python
uv run download                      # 3. GBIF + SIMBIO + BCN a data/ (unos minutos)
# 3b. Dryad no se puede descargar automáticamente (la página exige un captcha y no ofrece API).
#     Bajar el CSV a mano desde https://doi.org/10.5061/dryad.k6djh9wj8
#     y guardarlo como data/observations/dryad_puma.csv (necesita las columnas detection y country)
uv run to_sql                        # 4. genera data/sql/*.sql
docker compose run --rm load         # 5. carga todo y muestra cuántas observaciones se aceptaron
docker compose run --rm queries      # 6. consultas
```

## Operación

```bash
docker compose run --rm reload       # recarga incremental de observaciones (tras uv run to_sql), refresca vistas y muestra pudu.load_log
docker compose run --rm maintenance  # pg_dump a backups/ y VACUUM ANALYZE (programable con scripts/crontab.example)
docker compose run --rm explain      # EXPLAIN ANALYZE de las consultas principales
docker compose run --rm crud_demo    # demo de CRUD con integridad (se revierte)
docker compose run --rm model        # descripción del modelo lógico implementado (tablas, columnas, restricciones, índices, rutinas)
docker compose --profile tools up -d scheduler   # respaldo y VACUUM/ANALYZE cada semana (MAINTENANCE_INTERVAL_HOURS, KEEP_DAYS)

uv run export observations --species pudu --from 2015-01-01 --to 2025-12-31 --region 10 --format csv
uv run export layer risk_zone --format geojson   # risk_zone, safe_zone, settlement_buffer, water_mask, pudu_risk
```

Los archivos exportados quedan en `exports/`.

## Análisis avanzado

```bash
docker compose run --rm advanced     # crea clústeres, grilla de riesgo, funciones y vistas de QGIS en una base ya cargada (load ya los incluye)
docker compose run --rm analysis     # calibración de DBSCAN, clústeres, grilla, series temporales y prueba de sesgo con puntos aleatorios
docker compose run --rm quality      # revisión de calidad de datos (solo informa, no corrige)
docker compose run --rm perf         # cada optimización medida contra su alternativa (revierte todo, tarda varios minutos)
```

* `pudu.pudu_clusters(eps_m, min_puntos, incertidumbre_max_m)`: DBSCAN sobre los pudúes fuera del agua, en UTM 18S. Agrupa por coordenada distinta y aplica el mínimo como pudúes por clúster. Por defecto 1000 m y 10 pudúes. `pudu.mv_pudu_cluster` guarda el resultado por defecto.
* `pudu.mv_risk_grid`: grilla hexagonal de 1500 m de lado sobre las comunas con pudúes. Cuenta pudúes, pumas y perros, kilómetros de camino, parte cubierta por buffers de asentamientos y parte de agua. Los umbrales están al inicio de la vista (`p`). Clase `bajo` con 0 o 1 amenazas activas, `medio` con 2, `alto` con 3 o 4 y `agua` si más de la mitad de la celda es agua.
* `pudu.observation_counts(periodo, especie, región)` con periodo `year` o `month`, y `pudu.threat_trend_by_year(radio_m, ventana_años, incertidumbre_max_m)`.
* `pudu.refresh_derived()` refresca también las vistas nuevas.

## Calidad de datos

`docker compose run --rm quality` solo informa y no corrige. Se decidió así en los tres casos.

* Comunas BCN que se solapan. Hay 236 pares y 8 son área real (Huara con Camiña, Colchane, Pica, Pozo Almonte, Camarones y Alto Hospicio, y Zona sin demarcar con Natales y con O'Higgins). Los demás son franjas. Ninguna observación cae en una zona solapada, por lo que ninguna tiene comuna ambigua.
* Observaciones sobre cuerpos de agua (54 pudú, 58 perro, 37 puma). Se conservan y las excluye el análisis de riesgo (`in_water` en `pudu.mv_pudu_risk`).
* Incertidumbre mayor a 1000 m (412 pudú, 361 puma, 27 perro). Se conservan y se filtran con el parámetro `incertidumbre_max_m` (1000 por defecto).

## QGIS

Capas listas en el esquema `pudu` con prefijo `qgis_` (`qgis_pudu`, `qgis_puma`, `qgis_dog`, `qgis_pudu_risk`, `qgis_settlement_buffer`, `qgis_risk_zone`, `qgis_safe_zone`, `qgis_water`, `qgis_snaspe`, `qgis_pudu_cluster`, `qgis_risk_grid`). Conexión: host `localhost`, puerto `5435`, base `pudu`, usuario y clave `postgres`.

## Reemplazo de capas BCN (RF17)

```bash
uv run download bcn                  # tras borrar data/bcn/<capa> de las capas nuevas
uv run to_sql
docker compose run --rm replace_bcn  # conserva las observaciones, reasigna comunas y refresca las vistas materializadas
```

Si BCN elimina una comuna con observaciones, estas pasan a la comuna vigente más cercana. Cualquier error revierte toda la transacción.

## Asentamientos

`pudu.settlement_buffer_m(clase_topo)` define qué clases de toponimia son asentamientos rurales (Centro Poblado, Localidad Rural, Caserío, Estancias y Haciendas, Recinto Minero) y su radio (1000 m, 500 m para estancias). Es la única definición, la usan las vistas, las funciones y las consultas.

## Parámetros de análisis

`pudu.pudu_threats(radio_m, ventana_años, incertidumbre_max_m)` cuenta perros, pumas, caminos y asentamientos por pudú. Por defecto usa ±2 años y descarta registros con incertidumbre mayor a 1000 m. Pasar `null` desactiva cada filtro.

CRUD de caminos, áreas protegidas, masas de agua, áreas urbanas y topónimos: funciones `pudu.add_*`, `pudu.update_*` y `pudu.delete_*` (sql/crud.sql).
