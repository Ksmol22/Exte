/* =====================================================================
   DIAGNÓSTICO DE RENDIMIENTO Y PARALELISMO - SQL Server
   - Solo lectura: no cambia nada en el servidor.
   - Requiere permiso VIEW SERVER STATE.
   - Cambia "TuBase" (sección 10) por tu base de datos principal.
   - Ejecútalo en SSMS con "Resultados en texto" (Ctrl+T) para copiar todo.
   ===================================================================== */
SET NOCOUNT ON;

PRINT '=== 1. VERSIÓN Y HARDWARE ===';
SELECT
    CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(30))  AS version,
    CAST(SERVERPROPERTY('Edition')        AS nvarchar(60))  AS edicion,
    si.cpu_count                                            AS cpus_logicas,
    (SELECT COUNT(*) FROM sys.dm_os_nodes
      WHERE node_state_desc = 'ONLINE')                     AS nodos_numa,
    si.physical_memory_kb / 1024                            AS ram_total_mb,
    DATEDIFF(HOUR, si.sqlserver_start_time, SYSDATETIME())  AS horas_desde_reinicio
FROM sys.dm_os_sys_info AS si;

PRINT '=== 2. NÚCLEOS POR NODO NUMA ===';
SELECT parent_node_id AS nodo_numa, COUNT(*) AS nucleos
FROM sys.dm_os_schedulers
WHERE status = 'VISIBLE ONLINE'
GROUP BY parent_node_id;

PRINT '=== 3. CONFIGURACIÓN DEL SERVIDOR ===';
SELECT CAST(name AS nvarchar(40)) AS opcion, value_in_use AS valor
FROM sys.configurations
WHERE name IN ('max degree of parallelism',
               'cost threshold for parallelism',
               'max server memory (MB)',
               'min server memory (MB)',
               'optimize for ad hoc workloads');

PRINT '=== 4. TOP 15 ESPERAS (desde el último reinicio) ===';
WITH w AS (
    SELECT wait_type, wait_time_ms, signal_wait_time_ms, waiting_tasks_count
    FROM sys.dm_os_wait_stats
    WHERE wait_time_ms > 0
      AND wait_type NOT IN (
        'BROKER_EVENTHANDLER','BROKER_RECEIVE_WAITFOR','BROKER_TASK_STOP','BROKER_TO_FLUSH','BROKER_TRANSMITTER',
        'CHECKPOINT_QUEUE','CHKPT','CLR_AUTO_EVENT','CLR_MANUAL_EVENT','CLR_SEMAPHORE',
        'DBMIRROR_DBM_EVENT','DBMIRROR_EVENTS_QUEUE','DBMIRROR_WORKER_QUEUE','DBMIRRORING_CMD',
        'DIRTY_PAGE_POLL','DISPATCHER_QUEUE_SEMAPHORE','EXECSYNC','FSAGENT',
        'FT_IFTS_SCHEDULER_IDLE_WAIT','FT_IFTSHC_MUTEX',
        'HADR_CLUSAPI_CALL','HADR_FILESTREAM_IOMGR_IOCOMPLETION','HADR_LOGCAPTURE_WAIT',
        'HADR_NOTIFICATION_DEQUEUE','HADR_TIMER_TASK','HADR_WORK_QUEUE',
        'KSOURCE_WAKEUP','LAZYWRITER_SLEEP','LOGMGR_QUEUE','MEMORY_ALLOCATION_EXT','ONDEMAND_TASK_QUEUE',
        'PARALLEL_REDO_DRAIN_WORKER','PARALLEL_REDO_LOG_CACHE','PARALLEL_REDO_TRAN_LIST',
        'PARALLEL_REDO_WORKER_SYNC','PARALLEL_REDO_WORKER_WAIT_WORK',
        'PREEMPTIVE_XE_GETTARGETSTATE','PWAIT_ALL_COMPONENTS_INITIALIZED','PWAIT_DIRECTLOGCONSUMER_GETNEXT',
        'QDS_PERSIST_TASK_MAIN_LOOP_SLEEP','QDS_ASYNC_QUEUE','QDS_CLEANUP_STALE_QUERIES_TASK_MAIN_LOOP_SLEEP',
        'QDS_SHUTDOWN_QUEUE','REDO_THREAD_PENDING_WORK','REQUEST_FOR_DEADLOCK_SEARCH','RESOURCE_QUEUE',
        'SERVER_IDLE_CHECK','SLEEP_BPOOL_FLUSH','SLEEP_DBSTARTUP','SLEEP_DCOMSTARTUP','SLEEP_MASTERDBREADY',
        'SLEEP_MASTERMDREADY','SLEEP_MASTERUPGRADED','SLEEP_MSDBSTARTUP','SLEEP_SYSTEMTASK','SLEEP_TASK',
        'SLEEP_TEMPDBSTARTUP','SNI_HTTP_ACCEPT','SOS_WORK_DISPATCHER','SP_SERVER_DIAGNOSTICS_SLEEP',
        'SQLTRACE_BUFFER_FLUSH','SQLTRACE_INCREMENTAL_FLUSH_SLEEP','SQLTRACE_WAIT_ENTRIES',
        'UCS_SESSION_REGISTRATION','VDI_CLIENT_OTHER','WAIT_FOR_RESULTS','WAITFOR','WAITFOR_TASKSHUTDOWN',
        'WAIT_XTP_RECOVERY','WAIT_XTP_HOST_WAIT','WAIT_XTP_OFFLINE_CKPT_NEW_LOG','WAIT_XTP_CKPT_CLOSE',
        'XE_DISPATCHER_JOIN','XE_DISPATCHER_WAIT','XE_TIMER_EVENT')
)
SELECT TOP (15)
    CAST(wait_type AS nvarchar(45))                                          AS tipo_espera,
    CAST(100.0 * wait_time_ms / SUM(wait_time_ms) OVER () AS decimal(5,1))   AS pct,
    CAST(wait_time_ms / 1000.0 AS decimal(18,0))                             AS espera_seg,
    CAST(100.0 * signal_wait_time_ms / NULLIF(wait_time_ms,0) AS decimal(5,1)) AS pct_cpu,
    CAST(1.0 * wait_time_ms / NULLIF(waiting_tasks_count,0) AS decimal(18,1)) AS ms_promedio
FROM w
ORDER BY wait_time_ms DESC;

PRINT '=== 5. MEMORIA ===';
SELECT CAST(RTRIM(counter_name) AS nvarchar(35)) AS contador, cntr_value AS valor
FROM sys.dm_os_performance_counters
WHERE (object_name LIKE '%Buffer Manager%' AND counter_name = 'Page life expectancy')
   OR (object_name LIKE '%Memory Manager%' AND counter_name IN
        ('Memory Grants Pending','Total Server Memory (KB)','Target Server Memory (KB)'));

PRINT '=== 6. LATENCIA DE DISCO (top 15 archivos) ===';
SELECT TOP (15)
    CAST(DB_NAME(vfs.database_id) AS nvarchar(30))                                   AS base,
    mf.type_desc                                                                     AS tipo,
    CAST(RIGHT(mf.physical_name, 50) AS nvarchar(50))                                AS archivo,
    CAST(1.0 * vfs.io_stall_read_ms  / NULLIF(vfs.num_of_reads,0)  AS decimal(10,1)) AS ms_lectura,
    CAST(1.0 * vfs.io_stall_write_ms / NULLIF(vfs.num_of_writes,0) AS decimal(10,1)) AS ms_escritura
FROM sys.dm_io_virtual_file_stats(NULL, NULL) AS vfs
JOIN sys.master_files AS mf
  ON mf.database_id = vfs.database_id AND mf.file_id = vfs.file_id
ORDER BY vfs.io_stall DESC;

PRINT '=== 7. ARCHIVOS DE TEMPDB ===';
SELECT CAST(name AS nvarchar(30)) AS nombre, type_desc AS tipo,
       size * 8 / 1024 AS tam_mb,
       CASE WHEN is_percent_growth = 1 THEN CAST(growth AS varchar(10)) + '%'
            ELSE CAST(growth * 8 / 1024 AS varchar(10)) + ' MB' END AS crecimiento
FROM tempdb.sys.database_files;

PRINT '=== 8. CONFIGURACIÓN DE LAS BASES DE DATOS ===';
SELECT CAST(name AS nvarchar(30))  AS base,
       compatibility_level         AS compat,
       is_read_committed_snapshot_on AS rcsi,
       is_query_store_on           AS query_store,
       recovery_model_desc         AS recuperacion,
       is_auto_update_stats_on     AS auto_stats
FROM sys.databases
WHERE database_id > 4;

PRINT '=== 9. TOP 10 CONSULTAS POR CPU (revisa el texto antes de compartirlo) ===';
SELECT TOP (10)
    CAST(DB_NAME(st.dbid) AS nvarchar(25))                                        AS base,
    qs.execution_count                                                            AS ejecuciones,
    CAST(qs.total_worker_time / 1000.0 / qs.execution_count AS decimal(18,1))     AS cpu_ms_prom,
    CAST(qs.total_elapsed_time / 1000.0 / qs.execution_count AS decimal(18,1))    AS duracion_ms_prom,
    qs.total_logical_reads / qs.execution_count                                   AS lecturas_prom,
    qs.max_dop                                                                    AS max_dop_usado,
    CAST(LEFT(REPLACE(REPLACE(SUBSTRING(st.text, qs.statement_start_offset/2 + 1,
        (CASE qs.statement_end_offset WHEN -1 THEN DATALENGTH(st.text)
              ELSE qs.statement_end_offset END - qs.statement_start_offset)/2 + 1),
        CHAR(13), ' '), CHAR(10), ' '), 200) AS nvarchar(200))                   AS consulta
FROM sys.dm_exec_query_stats AS qs
CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) AS st
ORDER BY qs.total_worker_time DESC;

PRINT '=== 10. TOP 10 ÍNDICES FALTANTES ===';
SELECT TOP (10)
    CAST(mid.statement AS nvarchar(60))            AS tabla,
    CAST(mid.equality_columns AS nvarchar(80))     AS col_igualdad,
    CAST(mid.inequality_columns AS nvarchar(80))   AS col_desigualdad,
    CAST(mid.included_columns AS nvarchar(100))    AS col_incluidas,
    migs.user_seeks + migs.user_scans              AS usos,
    CAST(migs.avg_user_impact AS decimal(5,1))     AS mejora_pct
FROM sys.dm_db_missing_index_details AS mid
JOIN sys.dm_db_missing_index_groups AS mig ON mig.index_handle = mid.index_handle
JOIN sys.dm_db_missing_index_group_stats AS migs ON migs.group_handle = mig.index_group_handle
ORDER BY migs.avg_total_user_cost * migs.avg_user_impact * (migs.user_seeks + migs.user_scans) DESC;

PRINT '=== 11. ÍNDICES SIN USO (base actual) ===';
-- USE TuBase;   -- <- descomenta y cambia el nombre, o ejecuta con tu base seleccionada
SELECT TOP (10)
    CAST(OBJECT_NAME(i.object_id) AS nvarchar(40)) AS tabla,
    CAST(i.name AS nvarchar(50))                   AS indice,
    ISNULL(us.user_updates, 0)                     AS escrituras
FROM sys.indexes AS i
LEFT JOIN sys.dm_db_index_usage_stats AS us
  ON us.object_id = i.object_id AND us.index_id = i.index_id AND us.database_id = DB_ID()
WHERE OBJECTPROPERTY(i.object_id, 'IsUserTable') = 1
  AND i.index_id > 1 AND i.is_primary_key = 0 AND i.is_unique_constraint = 0
  AND ISNULL(us.user_seeks + us.user_scans + us.user_lookups, 0) = 0
ORDER BY escrituras DESC;
