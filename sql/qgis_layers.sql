-- Vistas para QGIS. La primera columna es un entero único (QGIS la propone como "Feature id")
-- y la geometría lleva tipo y SRID explícitos, para que QGIS no pregunte por ellos.

create or replace view pudu.qgis_pudu as
select id, observation_date, date_precision, source, uncertainty_m, locality, municipality, region,
       geom::geometry(point, 4326) as geom
from pudu.v_pudu;

create or replace view pudu.qgis_puma as
select id, observation_date, date_precision, source, uncertainty_m, locality, municipality, region,
       geom::geometry(point, 4326) as geom
from pudu.v_puma;

create or replace view pudu.qgis_dog as
select id, observation_date, date_precision, source, uncertainty_m, locality, municipality, region,
       geom::geometry(point, 4326) as geom
from pudu.v_dog;

create or replace view pudu.qgis_pudu_risk as
select p.id, p.observation_date, k.in_water, k.in_risk_zone, k.in_safe_zone, d.dist_m as distance_to_road_m,
       p.geom::geometry(point, 4326) as geom
from pudu.mv_pudu_risk k
join pudu.observation p on p.id = k.id
 and p.species_id = (select s.id from pudu.species s where s.code = 'pudu')
left join pudu.mv_pudu_road_distance d on d.id = k.id;

create or replace view pudu.qgis_settlement_buffer as
select toponym_id as id, topo_class, geom::geometry(polygon, 4326) as geom
from pudu.mv_settlement_buffer;

create or replace view pudu.qgis_risk_zone as
select (row_number() over ())::integer as id, 'zona a restringir'::text as name,
       round((st_area(geom::geography) / 1e6)::numeric, 2) as area_km2,
       geom::geometry(multipolygon, 4326) as geom
from pudu.mv_risk_zone;

create or replace view pudu.qgis_safe_zone as
select (row_number() over ())::integer as id, 'zona apta'::text as name,
       round((st_area(geom::geography) / 1e6)::numeric, 2) as area_km2,
       geom::geometry(multipolygon, 4326) as geom
from pudu.mv_safe_zone;

create or replace view pudu.qgis_water as
select (row_number() over ())::integer as id, 'cuerpos de agua'::text as name,
       geom::geometry(multipolygon, 4326) as geom
from pudu.mv_water_union;

create or replace view pudu.qgis_snaspe as
select id, name, protected_area_type, area_km2, geom::geometry(multipolygon, 4326) as geom
from pudu.protected_area;

create or replace view pudu.qgis_pudu_cluster as
select cluster_id as id, pudus, first_date, last_date, area_km2, pudus_per_km2, geom
from pudu.mv_pudu_cluster;

create or replace view pudu.qgis_risk_grid as
select cell_id as id, area_km2, pudus, pumas, dogs, road_km, settlement_share, water_share, threats, risk_class, geom
from pudu.mv_risk_grid;
