import 'package:flutter/material.dart';
import 'package:showcaseview/showcaseview.dart';

import '../../services/tour_service.dart';

/// Metadatos de un paso individual dentro de un recorrido guiado.
class TourStepContent {
  final String title;
  final String description;
  final IconData icon;
  final String? shortcut;
  final TooltipPosition? position;

  /// Marca este paso como tarjeta de bienvenida (Paso 1 del recorrido).
  final bool isWelcome;

  /// Viñetas opcionales que resumen las capacidades del módulo en la bienvenida.
  final List<String> highlights;

  const TourStepContent({
    required this.title,
    required this.description,
    required this.icon,
    this.shortcut,
    this.position,
    this.isWelcome = false,
    this.highlights = const [],
  });
}

/// Catálogo centralizado de textos, títulos e íconos para todas las pantallas
/// cubiertas por el sistema de ayuda guiada.
class TourCatalog {
  const TourCatalog._();

  // ── 1. Shell principal (MainScreen) ───────────────────────────────────────
  static const mainConnection = TourStepContent(
    title: 'Estado de conexión',
    description:
        'Muestra si el servidor de SIRWEB está en línea y disponible para compilar, consultar y ejecutar objetos Oracle.',
    icon: Icons.wifi_rounded,
    position: TooltipPosition.bottom,
  );

  static const mainSchemaTree = TourStepContent(
    title: 'Explorador de esquema',
    description:
        'Abre o cierra el panel lateral con el árbol de objetos del esquema Oracle (tablas, vistas, paquetes, funciones, procedimientos y triggers).',
    icon: Icons.account_tree_outlined,
    position: TooltipPosition.bottom,
  );

  static const mainSchemaQuickSearch = TourStepContent(
    title: 'Búsqueda rápida de esquema',
    description:
        'Abre la paleta de búsqueda instantánea para localizar y abrir cualquier objeto del esquema Oracle sin salir del teclado.',
    icon: Icons.manage_search_rounded,
    shortcut: 'Ctrl+K',
    position: TooltipPosition.bottom,
  );

  static const mainDocumentMenu = TourStepContent(
    title: 'Menú de documentos y archivos',
    description:
        'Despliega accesos rápidos para crear un objeto Oracle, un procedimiento dinámico, un documento en blanco, una hoja SQL o abrir un archivo local del disco.',
    icon: Icons.note_add_outlined,
    position: TooltipPosition.bottom,
  );

  static const mainNewObjectWizard = TourStepContent(
    title: 'Nuevo objeto o plantilla Oracle / SQL',
    description:
        'Abre el asistente guiado para crear paquetes, procedimientos, funciones, triggers o scripts SQL a partir de plantillas estructuradas.',
    icon: Icons.library_add_outlined,
    position: TooltipPosition.bottom,
  );

  static const mainExecutePlsql = TourStepContent(
    title: 'Ejecutar objeto PL/SQL',
    description:
        'Permite invocar un procedimiento o función PL/SQL ingresando sus parámetros de entrada y visualizando los resultados de salida.',
    icon: Icons.play_circle_outline_rounded,
    shortcut: 'Ctrl+Shift+E',
    position: TooltipPosition.bottom,
  );

  static const mainSqlExecutor = TourStepContent(
    title: 'Ejecutor SQL / PL-SQL',
    description:
        'Abre una nueva pestaña de hoja SQL para escribir y ejecutar consultas SELECT, bloques anónimos PL/SQL, DDL y planes de ejecución.',
    icon: Icons.dataset_outlined,
    position: TooltipPosition.bottom,
  );

  static const mainBatchTransfer = TourStepContent(
    title: 'Transferencia por lote',
    description:
        'Promueve y compila múltiples procedimientos u objetos hacia uno o varios ambientes Oracle de destino en una sola operación.',
    icon: Icons.sync_alt_rounded,
    position: TooltipPosition.bottom,
  );

  static const mainBulkBackup = TourStepContent(
    title: 'Backup masivo de objetos',
    description:
        'Exporta y respalda en lote el código fuente de múltiples objetos y procedimientos del ambiente seleccionado.',
    icon: Icons.cloud_download_outlined,
    position: TooltipPosition.bottom,
  );

  static const mainPasteDiff = TourStepContent(
    title: 'Comparar texto (Paste Diff)',
    description:
        'Abre un comparador lado a lado para pegar cualquier par de códigos o textos y revisar sus diferencias línea por línea.',
    icon: Icons.difference_outlined,
    position: TooltipPosition.bottom,
  );

  static const mainDeployTickets = TourStepContent(
    title: 'Tickets de pase / despliegue',
    description:
        'Administra los tickets de despliegue, el archivo index.txt de Git, sus objetos asociados y la integración con Azure DevOps.',
    icon: Icons.confirmation_number_outlined,
    position: TooltipPosition.bottom,
  );

  static const mainTemplatesCatalog = TourStepContent(
    title: 'Catálogo de plantillas',
    description:
        'Consulta, crea y reutiliza plantillas predefinidas de código PL/SQL y SQL para acelerar el desarrollo.',
    icon: Icons.auto_awesome_motion_rounded,
    position: TooltipPosition.bottom,
  );

  static const mainNotes = TourStepContent(
    title: 'Notas y documentación',
    description:
        'Abre tu gestor de notas en Markdown para guardar apuntes técnicos, consultas útiles y documentación de tareas.',
    icon: Icons.sticky_note_2_outlined,
    shortcut: 'Ctrl+Shift+N',
    position: TooltipPosition.bottom,
  );

  static const mainNotifications = TourStepContent(
    title: 'Centro de notificaciones',
    description:
        'Muestra alertas y avisos recientes del sistema, tareas completadas y novedades en tiempo real.',
    icon: Icons.notifications_none_rounded,
    position: TooltipPosition.bottom,
  );

  static const mainAppConsole = TourStepContent(
    title: 'Consola de logs de la app',
    description:
        'Abre la consola interna de diagnóstico para inspeccionar trazas HTTP, eventos y errores técnicos de la aplicación.',
    icon: Icons.terminal_rounded,
    position: TooltipPosition.bottom,
  );

  static const mainUser = TourStepContent(
    title: 'Usuario activo',
    description:
        'Identifica el usuario actual utilizado al guardar procedimientos, registrar auditoría y gestionar pases.',
    icon: Icons.person_outline_rounded,
    position: TooltipPosition.bottom,
  );

  static const mainSessionRestore = TourStepContent(
    title: 'Restaurar pestañas al iniciar',
    description:
        'Activa o desactiva el guardado automático de sesión para recuperar tus pestañas abiertas al volver a abrir la aplicación.',
    icon: Icons.tab_rounded,
    position: TooltipPosition.bottom,
  );

  static const mainThemeSelector = TourStepContent(
    title: 'Tema visual y editor',
    description:
        'Cambia entre temas claros y oscuros y selecciona la paleta de colores para la interfaz y el editor Monaco.',
    icon: Icons.palette_outlined,
    position: TooltipPosition.bottom,
  );

  static const mainServerConfig = TourStepContent(
    title: 'Servidor y ambientes Oracle',
    description:
        'Configura la URL del servidor SIRWEB, tiempos de espera y los ambientes Oracle disponibles.',
    icon: Icons.dns_outlined,
    position: TooltipPosition.bottom,
  );

  static const mainGitConfig = TourStepContent(
    title: 'Configuración de repositorio Git',
    description:
        'Define la ruta del repositorio Git local y los parámetros usados para los tickets de pase y control de versiones.',
    icon: Icons.source_outlined,
    position: TooltipPosition.bottom,
  );

  static const mainShortcuts = TourStepContent(
    title: 'Atajos de teclado',
    description:
        'Abre la referencia rápida de todos los atajos disponibles para navegar, compilar, buscar y editar con mayor rapidez.',
    icon: Icons.keyboard_outlined,
    shortcut: 'F1',
    position: TooltipPosition.bottom,
  );

  static const mainHelpButton = TourStepContent(
    title: 'Ayuda guiada siempre disponible',
    description:
        'Desde este botón puedes repetir en cualquier momento la guía de la pantalla activa, ver la guía de la barra principal o reiniciar todos los recorridos.',
    icon: Icons.help_outline_rounded,
    position: TooltipPosition.bottom,
  );

  static const mainTabBar = TourStepContent(
    title: 'Barra de pestañas de trabajo',
    description:
        'Trabaja con múltiples buscadores, procedimientos, fuentes de objetos y hojas SQL a la vez. Puedes reordenar pestañas arrastrándolas y abrir nuevas con el botón +.',
    icon: Icons.tab_rounded,
    shortcut: 'Ctrl+T / Ctrl+W',
    position: TooltipPosition.bottom,
  );

  /// Lista ordenada de todos los pasos de la pantalla principal.
  static const List<TourStepContent> mainShellSteps = [
    mainConnection,
    mainSchemaTree,
    mainSchemaQuickSearch,
    mainDocumentMenu,
    mainNewObjectWizard,
    mainExecutePlsql,
    mainSqlExecutor,
    mainBatchTransfer,
    mainBulkBackup,
    mainPasteDiff,
    mainDeployTickets,
    mainTemplatesCatalog,
    mainNotes,
    mainNotifications,
    mainAppConsole,
    mainUser,
    mainSessionRestore,
    mainThemeSelector,
    mainServerConfig,
    mainGitConfig,
    mainShortcuts,
    mainHelpButton,
    mainTabBar,
  ];

  // ── 2. Buscador de procedimientos (SearchTabView) ─────────────────────────
  static const searchAmbiente = TourStepContent(
    title: 'Selector de ambiente Oracle',
    description:
        'Elige el ambiente (DESA, QA, DEMO, PROD, etc.) sobre el que se realizarán las búsquedas y aperturas de procedimientos en esta pestaña.',
    icon: Icons.storage_rounded,
    position: TooltipPosition.bottom,
  );

  static const searchInput = TourStepContent(
    title: 'Búsqueda por código o contenido',
    description:
        'Escribe parte del nombre del procedimiento o texto dentro de su código PL/SQL y presiona Enter para filtrar resultados rápidamente.',
    icon: Icons.search_rounded,
    position: TooltipPosition.bottom,
  );

  static const searchFilters = TourStepContent(
    title: 'Filtros avanzados',
    description:
        'Acota los resultados por tipo de configuración (P, V, O, I, D, J) y estado (Activos, Inactivos o Todos). El contador indica cuántos filtros están activos.',
    icon: Icons.filter_list_rounded,
    position: TooltipPosition.bottom,
  );

  static const searchNewProc = TourStepContent(
    title: 'Nuevo procedimiento dinámico',
    description:
        'Crea un procedimiento dinámico nuevo directamente en el ambiente seleccionado, con código inicial y configuración.',
    icon: Icons.add_circle_outline_rounded,
    position: TooltipPosition.bottom,
  );

  static const searchResults = TourStepContent(
    title: 'Lista de resultados y accesos rápidos',
    description:
        'Haz clic en una tarjeta para abrir el procedimiento en el editor, ábrelo en una nueva pestaña o usa los accesos directos cuando la lista esté vacía.',
    icon: Icons.view_list_rounded,
    position: TooltipPosition.top,
  );

  // ── 3. Editor de procedimientos (CodeEditorPanel) ─────────────────────────
  static const editorDocTabs = TourStepContent(
    title: 'Documentos abiertos en esta pestaña',
    description:
        'Alterna entre procedimientos abiertos dentro del mismo editor conservando el historial de deshacer y los cambios pendientes de cada uno.',
    icon: Icons.layers_outlined,
    position: TooltipPosition.bottom,
  );

  static const editorToolbarPrimary = TourStepContent(
    title: 'Guardar, compilar y ejecutar',
    description:
        'Guarda cambios en la base de datos, compila para validar sintaxis y errores Oracle, o ejecuta pruebas rápidas del procedimiento actual.',
    icon: Icons.play_arrow_rounded,
    shortcut: 'Ctrl+S / F5',
    position: TooltipPosition.bottom,
  );

  static const editorToolbarCompare = TourStepContent(
    title: 'Comparar, transferir e historial',
    description:
        'Compara el código con otros ambientes, transfiere el procedimiento a destino, consulta su historial o restaura respaldos previos.',
    icon: Icons.compare_arrows_rounded,
    position: TooltipPosition.bottom,
  );

  static const editorToolbarTools = TourStepContent(
    title: 'Snippets, variables y consultas rápidas',
    description:
        'Inserta snippets y variables del entorno, consulta información de eventos/datos/usos y divide el editor en dos vistas del mismo archivo.',
    icon: Icons.code_rounded,
    shortcut: 'Alt+I / Alt+D',
    position: TooltipPosition.bottom,
  );

  static const editorCanvas = TourStepContent(
    title: 'Área de edición PL/SQL (Monaco)',
    description:
        'Editor avanzado con autocompletado Oracle, validación de sintaxis en tiempo real, búsqueda (Ctrl+F), ir a definición (F12) y menú contextual con clic derecho.',
    icon: Icons.edit_note_rounded,
    shortcut: 'F12 / Ctrl+F',
    position: TooltipPosition.top,
  );

  // ── 4. Ejecutor SQL (SqlExecutorPage) ─────────────────────────────────────
  static const sqlAmbiente = TourStepContent(
    title: 'Ambiente de ejecución SQL',
    description:
        'Define en qué base de datos Oracle se ejecutarán tus sentencias. En ambientes de producción la barra se resalta en rojo como advertencia.',
    icon: Icons.storage_rounded,
    position: TooltipPosition.bottom,
  );

  static const sqlExecute = TourStepContent(
    title: 'Ejecutar sentencia, script completo o Explain Plan',
    description:
        'Ejecuta solo la sentencia bajo el cursor o la selección actual (Ctrl+Enter), todo el script (F5) o inspecciona el plan de ejecución de un SELECT (F10).',
    icon: Icons.play_circle_filled_rounded,
    shortcut: 'Ctrl+Enter / F5 / F10',
    position: TooltipPosition.bottom,
  );

  static const sqlFilesAndSnippets = TourStepContent(
    title: 'Archivos locales, snippets y plantillas',
    description:
        'Crea un script limpio, abre o guarda archivos .sql en disco y reutiliza snippets interactivos o plantillas de consultas.',
    icon: Icons.folder_open_rounded,
    shortcut: 'Ctrl+S / Ctrl+J',
    position: TooltipPosition.bottom,
  );

  static const sqlLimitsAndTx = TourStepContent(
    title: 'Timeout, límite de filas y transacciones',
    description:
        'Ajusta el tiempo máximo de espera y el tope de filas por consulta. Cuando haya DML pendiente aparecerán aquí los botones COMMIT y ROLLBACK.',
    icon: Icons.speed_rounded,
    position: TooltipPosition.bottom,
  );

  static const sqlEditorArea = TourStepContent(
    title: 'Editor de consultas SQL / PL-SQL',
    description:
        'Escribe múltiples sentencias separadas por punto y coma o bloques PL/SQL con variables bind. También puedes dividir el editor en 2 paneles.',
    icon: Icons.code_off_rounded,
    shortcut: 'F12 / Ctrl+F',
    position: TooltipPosition.top,
  );

  static const sqlResultsArea = TourStepContent(
    title: 'Panel de resultados y barra de estado',
    description:
        'Explora los resultados en grilla filtrable y exportable, consola de salida, Explain Plan, trazas HTTP del servidor e historial de ejecuciones.',
    icon: Icons.table_chart_outlined,
    position: TooltipPosition.top,
  );

  // ── 5. Visor / Editor de objetos Oracle (ObjectSourcePage) ────────────────
  static const objSourceHeader = TourStepContent(
    title: 'Objeto Oracle y ambiente activo',
    description:
        'Muestra el nombre, tipo (PACKAGE, FUNCTION, PROCEDURE, TRIGGER, VIEW, etc.) y ambiente del objeto abierto, con pestañas para spec/body o múltiples documentos.',
    icon: Icons.code_rounded,
    position: TooltipPosition.bottom,
  );

  static const objSourceActions = TourStepContent(
    title: 'Acciones de compilación, edición y comparación',
    description:
        'Compila cambios directamente en Oracle, guarda o exporta el archivo, compara con otro ambiente, formatea el código o recarga la última versión desde BD.',
    icon: Icons.build_outlined,
    shortcut: 'Ctrl+S / F5',
    position: TooltipPosition.bottom,
  );

  static const objSourceEditor = TourStepContent(
    title: 'Editor fuente del objeto (Monaco)',
    description:
        'Inspecciona o edita el DDL/PL-SQL completo con resaltado de sintaxis, búsqueda (Ctrl+F), navegación a definiciones (F12) y vista dividida.',
    icon: Icons.edit_document,
    shortcut: 'Ctrl+F / F12',
    position: TooltipPosition.top,
  );

  // ── 6. Editor de texto y archivos locales (SimpleTextEditorPage) ──────────
  static const simpleTextHeader = TourStepContent(
    title: 'Archivo local y tipo de documento',
    description:
        'Indica el nombre, ruta y formato del archivo local abierto (.txt, .yaml, .json, .sql, etc.) y si tiene cambios sin guardar.',
    icon: Icons.description_outlined,
    position: TooltipPosition.bottom,
  );

  static const simpleTextActions = TourStepContent(
    title: 'Abrir, guardar y acciones del documento',
    description:
        'Guarda cambios en disco (Ctrl+S), guarda como otro archivo, inserta snippets o copia el contenido al portapapeles.',
    icon: Icons.save_outlined,
    shortcut: 'Ctrl+S',
    position: TooltipPosition.bottom,
  );

  static const simpleTextEditor = TourStepContent(
    title: 'Área de edición de texto (Monaco)',
    description:
        'Edita archivos de configuración, scripts o notas planas con búsqueda avanzada, múltiples cursores y deshacer/rehacer.',
    icon: Icons.edit_note_rounded,
    shortcut: 'Ctrl+F',
    position: TooltipPosition.top,
  );

  // ── 7. Explorador de esquema lateral (SchemaSidebar) ──────────────────────
  static const schemaSidebarAmbiente = TourStepContent(
    title: 'Ambiente y actualización del esquema',
    description:
        'Selecciona el ambiente Oracle del árbol y usa el botón de actualizar para sincronizar la lista de objetos desde la base de datos.',
    icon: Icons.storage_rounded,
    position: TooltipPosition.bottom,
  );

  static const schemaSidebarSearch = TourStepContent(
    title: 'Filtro instantáneo de objetos',
    description:
        'Filtra el árbol por nombre de tabla, paquete, procedimiento, función, vista o trigger en tiempo real.',
    icon: Icons.search_rounded,
    position: TooltipPosition.bottom,
  );

  static const schemaSidebarTree = TourStepContent(
    title: 'Árbol de objetos del esquema',
    description:
        'Expande cada categoría para abrir código fuente, ver columnas/índices, ejecutar objetos o abrirlos en una nueva pestaña.',
    icon: Icons.account_tree_outlined,
    position: TooltipPosition.top,
  );

  // ── 8. Nuevo objeto / plantilla (NewObjectDialog) ─────────────────────────
  static const newObjTypes = TourStepContent(
    title: 'Tipo de objeto Oracle / SQL',
    description:
        'Elige qué deseas crear: procedimiento, función, paquete, trigger, tipo, procedimiento dinámico o una hoja SQL en blanco.',
    icon: Icons.category_outlined,
    position: TooltipPosition.bottom,
  );

  static const newObjAmbiente = TourStepContent(
    title: 'Ambiente destino',
    description:
        'Define el ambiente Oracle donde se abrirá o creará el nuevo objeto.',
    icon: Icons.storage_rounded,
    position: TooltipPosition.bottom,
  );

  static const newObjTemplates = TourStepContent(
    title: 'Catálogo de plantillas y búsqueda',
    description:
        'Filtra y selecciona una plantilla predefinida como punto de partida o elige iniciar un documento en blanco.',
    icon: Icons.auto_awesome_motion_rounded,
    position: TooltipPosition.top,
  );

  static const newObjActions = TourStepContent(
    title: 'Crear y abrir en editor',
    description:
        'Confirma tu selección para generar la estructura inicial y abrirla directamente en una nueva pestaña de edición.',
    icon: Icons.check_circle_outline_rounded,
    position: TooltipPosition.top,
  );

  // ── 9. Nuevo procedimiento dinámico (NewProcedureDialog) ──────────────────
  static const newProcMeta = TourStepContent(
    title: 'Ambiente y configuración de regla',
    description:
        'Selecciona el ambiente Oracle y el tipo de configuración (D, P, V, O, I, J, etc.) que determina cómo SIRWEB invoca el procedimiento.',
    icon: Icons.tune_rounded,
    position: TooltipPosition.bottom,
  );

  static const newProcTemplates = TourStepContent(
    title: 'Plantillas de inicio rápido',
    description:
        'Elige una plantilla base para precargar la estructura del procedimiento o comienza desde cero.',
    icon: Icons.auto_awesome_motion_rounded,
    position: TooltipPosition.bottom,
  );

  static const newProcEditor = TourStepContent(
    title: 'Código inicial del procedimiento',
    description:
        'Escribe o ajusta el bloque PL/SQL / JavaScript inicial antes de compilar y guardar el procedimiento dinámico.',
    icon: Icons.code_rounded,
    position: TooltipPosition.top,
  );

  static const newProcActions = TourStepContent(
    title: 'Guardar y compilar',
    description:
        'Valida la compilación en Oracle y crea el nuevo procedimiento dinámico listo para editarse.',
    icon: Icons.save_rounded,
    position: TooltipPosition.top,
  );

  // ── 10. Ejecutar objeto PL/SQL (_LlamadaPlsqlModal) ───────────────────────
  static const execPlsqlTarget = TourStepContent(
    title: 'Ambiente y objeto a ejecutar',
    description:
        'Selecciona el ambiente Oracle, busca el procedimiento, función o miembro de paquete y elige su sobrecarga si aplica.',
    icon: Icons.search_rounded,
    position: TooltipPosition.bottom,
  );

  static const execPlsqlParams = TourStepContent(
    title: 'Parámetros de entrada / salida',
    description:
        'Completa los valores de los parámetros IN/IN OUT detectados automáticamente desde la firma Oracle y ajusta el timeout.',
    icon: Icons.input_rounded,
    position: TooltipPosition.top,
  );

  static const execPlsqlRun = TourStepContent(
    title: 'Ejecutar y revisar resultados',
    description:
        'Lanza la invocación en Oracle y revisa los parámetros OUT, valor de retorno, DBMS_OUTPUT o mensajes de error en el panel de salida.',
    icon: Icons.play_arrow_rounded,
    position: TooltipPosition.top,
  );

  // ── 11. Ejecutar procedimiento dinámico (_EjecutarProcedimientoModal) ─────
  static const execDynContext = TourStepContent(
    title: 'Contexto de ejecución SIRWEB',
    description:
        'Completa los parámetros de negocio (entidad, área, cotización, póliza, acción, etc.) según el tipo de configuración del procedimiento.',
    icon: Icons.assignment_outlined,
    position: TooltipPosition.bottom,
  );

  static const execDynRun = TourStepContent(
    title: 'Ejecutar prueba y consultar salida',
    description:
        'Ejecuta el procedimiento dinámico con los datos ingresados y revisa el resultado devuelto, trazas y posibles errores.',
    icon: Icons.play_circle_outline_rounded,
    position: TooltipPosition.top,
  );

  // ── 12. Transferencia por lote (BatchTransferPage) ────────────────────────
  static const batchSource = TourStepContent(
    title: 'Ambiente origen y búsqueda de objetos',
    description:
        'Elige el ambiente desde donde se leerán los objetos, filtra por categoría o nombre y selecciona los que deseas transferir.',
    icon: Icons.filter_alt_outlined,
    position: TooltipPosition.bottom,
  );

  static const batchList = TourStepContent(
    title: 'Selección de objetos a transferir',
    description:
        'Marca los procedimientos y objetos Oracle que formarán parte del lote. Puedes usar favoritos y selección múltiple.',
    icon: Icons.checklist_rounded,
    position: TooltipPosition.top,
  );

  static const batchTargets = TourStepContent(
    title: 'Ambientes destino y ejecución',
    description:
        'Selecciona uno o varios ambientes destino, revisa las opciones y lanza la transferencia masiva con seguimiento de estado por objeto.',
    icon: Icons.sync_alt_rounded,
    position: TooltipPosition.top,
  );

  // ── 13. Backup masivo (BulkBackupPage) ────────────────────────────────────
  static const bulkConfig = TourStepContent(
    title: 'Ambiente y configuración de respaldo',
    description:
        'Selecciona el ambiente Oracle, la carpeta o formato de salida y filtra las categorías de objetos a respaldar.',
    icon: Icons.folder_zip_outlined,
    position: TooltipPosition.bottom,
  );

  static const bulkSelection = TourStepContent(
    title: 'Objetos incluidos en el backup',
    description:
        'Marca los objetos que deseas exportar y consulta el resumen de selección antes de iniciar.',
    icon: Icons.checklist_rounded,
    position: TooltipPosition.top,
  );

  static const bulkRun = TourStepContent(
    title: 'Iniciar backup masivo',
    description:
        'Ejecuta la exportación en lote y monitorea el progreso en tiempo real hasta completar el respaldo.',
    icon: Icons.cloud_download_outlined,
    position: TooltipPosition.top,
  );

  // ── 14. Comparar texto — Paste Diff (PasteDiffPage) ───────────────────────
  static const pasteDiffToolbar = TourStepContent(
    title: 'Controles de comparación e historial',
    description:
        'Cambia el lenguaje de resaltado, intercambia origen y destino, accede a comparaciones recientes o cambia la vista del diff.',
    icon: Icons.difference_outlined,
    position: TooltipPosition.bottom,
  );

  static const pasteDiffEditors = TourStepContent(
    title: 'Editores origen y destino',
    description:
        'Pega texto desde el portapapeles o carga archivos locales en cada panel para compararlos al instante línea por línea.',
    icon: Icons.compare_arrows_rounded,
    position: TooltipPosition.top,
  );

  // ── 15. Tickets de pase / despliegue (DeployTicketsBrowserDialog) ─────────
  static const deployTabs = TourStepContent(
    title: 'Pestañas: Tickets y Candidatos (WIQL)',
    description:
        'Alterna entre "Tickets y Pases" (fichas locales de despliegue) y "Candidatos (WIQL)" (bandeja de Work Items de Azure DevOps listos para crear ficha). Esta guía recorrerá ambas pestañas automáticamente.',
    icon: Icons.confirmation_number_outlined,
    position: TooltipPosition.bottom,
  );

  static const deployHeaderDevOpsGit = TourStepContent(
    title: 'Conexión Azure DevOps, Git y actualización',
    description:
        'Verifica o renueva tu sesión de Azure DevOps, configura el repositorio Git local/remoto, abre el repositorio en el navegador o refresca manualmente el listado de tickets.',
    icon: Icons.hub_outlined,
    position: TooltipPosition.bottom,
  );

  static const deployDevOpsSummary = TourStepContent(
    title: 'Resumen y sincronización con Azure DevOps',
    description:
        'Muestra cuántos tickets están vinculados a un Work Item o pendientes de enlace, junto al botón de sincronización consolidada para actualizar estados desde Azure DevOps.',
    icon: Icons.cloud_sync_rounded,
    position: TooltipPosition.bottom,
  );

  static const deployFilters = TourStepContent(
    title: 'Búsqueda, ambientes, fechas y filtros avanzados',
    description:
        'Abre el panel lateral de filtros avanzados (autoriza, creador, tipo y estados DevOps), busca por NUSOL/título/URL, filtra por DB Origen/Destino, rango de fechas con presets o activa "Mis Tickets".',
    icon: Icons.filter_list_rounded,
    shortcut: 'Ctrl+F',
    position: TooltipPosition.bottom,
  );

  static const deployViewControls = TourStepContent(
    title: 'Vista, agrupación, densidad e Inspector',
    description:
        'Cambia entre vista de Lista o Tarjetas, agrupa por estado DevOps o ambiente destino, alterna densidad compacta/cómoda y abre o cierra el panel Inspector lateral (Ficha Local y Azure DevOps).',
    icon: Icons.view_sidebar_outlined,
    shortcut: 'Ctrl+I',
    position: TooltipPosition.bottom,
  );

  static const deployTicketsList = TourStepContent(
    title: 'Listado de tickets y acciones rápidas',
    description:
        'Cada ticket muestra su número copiable, flujo de ambientes y estado DevOps. Usa sus acciones rápidas para cambiar estado, certificar, abrir enlace, crear/enlazar hotfix Git, abrir carpeta, editar o abrir el menú contextual (clic derecho).',
    icon: Icons.assignment_turned_in_outlined,
    position: TooltipPosition.top,
  );

  static const deployPagination = TourStepContent(
    title: 'Paginación, tamaño de página y atajos',
    description:
        'Navega entre páginas, elige 25/50/100 filas por página, revisa la hora de última actualización y usa el teclado (↑↓ para navegar, Enter para abrir el inspector, Ctrl+F para buscar).',
    icon: Icons.last_page_rounded,
    position: TooltipPosition.top,
  );

  static const deployCandidatesToolbar = TourStepContent(
    title: 'Candidatos (WIQL): barra y acciones',
    description:
        'En la pestaña Candidatos ves el total de Work Items obtenidos desde Azure DevOps y cuántos ya tienen ficha local. Desde aquí puedes crear un "Nuevo WI", refrescar, desplegar filtros avanzados, cambiar densidad o ejecutar "Buscar".',
    icon: Icons.playlist_add_check_rounded,
    position: TooltipPosition.bottom,
  );

  static const deployCandidatesQuickFilters = TourStepContent(
    title: 'Filtros rápidos de Azure DevOps',
    description:
        'Filtra la consulta WIQL por Proyectos, Asignado a (nombre, correo o @Me), el acceso rápido "Mis WI", Estados activos y Tipos de Work Item. Los filtros aplicados aparecen como chips removibles.',
    icon: Icons.tune_rounded,
    position: TooltipPosition.bottom,
  );

  static const deployCandidatesList = TourStepContent(
    title: 'Work Items candidatos, fichas e inspector',
    description:
        'Revisa cada Work Item con su estado, asignado y etiquetas. Pulsa "Crear ficha" para generar el ticket de despliegue local (o "Con ficha" para abrirlo), ejecuta acciones rápidas (estado, certificación, comentarios) o pulsa Enter / clic para abrir el inspector lateral.',
    icon: Icons.fact_check_outlined,
    position: TooltipPosition.top,
  );

  static const deployContent = TourStepContent(
    title: 'Listado e inspector de ticket',
    description:
        'Selecciona un ticket para revisar sus objetos asociados, comentarios, adjuntos de Azure DevOps y ejecutar acciones de despliegue.',
    icon: Icons.view_sidebar_outlined,
    position: TooltipPosition.top,
  );

  // ── 16. Configuración de servidor (ServerConfigDialog) ────────────────────
  static const serverConfigTabs = TourStepContent(
    title: 'Secciones de configuración',
    description:
        'Navega entre la dirección del servidor SIRWEB, credenciales Oracle por ambiente, historial de auditoría y preferencias del editor.',
    icon: Icons.dns_outlined,
    position: TooltipPosition.bottom,
  );

  static const serverConfigBody = TourStepContent(
    title: 'Parámetros y prueba de conexión',
    description:
        'Edita la URL del servidor, prueba la conectividad y latencia (Ping), o administra los ambientes Oracle disponibles.',
    icon: Icons.settings_ethernet_rounded,
    position: TooltipPosition.top,
  );

  static const serverUrlCard = TourStepContent(
    title: 'Dirección base del servidor (REST / MCP)',
    description:
        'Define la URL del backend SIRWEB. Al guardarla, todas las consultas REST, MCP y ejecuciones se redirigen al instante sin reiniciar.',
    icon: Icons.link_rounded,
    position: TooltipPosition.bottom,
  );

  static const serverOracleOverview = TourStepContent(
    title: 'Ambientes Oracle y credenciales en caliente',
    description:
        'Desde esta pestaña consultas las credenciales vigentes de cada ambiente Oracle y aplicas rotaciones temporales en memoria sin reiniciar el servidor.',
    icon: Icons.key_rounded,
    position: TooltipPosition.bottom,
  );

  static const serverOracleAmbientes = TourStepContent(
    title: 'Selector de ambiente Oracle',
    description:
        'Elige el ambiente (Desa, Demo, QA, Replica o Prod) que deseas consultar o rotar y usa el botón refrescar para recargar su estado actual.',
    icon: Icons.layers_outlined,
    position: TooltipPosition.bottom,
  );

  static const serverOracleForm = TourStepContent(
    title: 'Credenciales del ambiente seleccionado',
    description:
        'Modifica usuario, contraseña (con botón para mostrar/ocultar), host y puerto del ambiente. Los cambios se marcan como pendientes hasta aplicarlos.',
    icon: Icons.vpn_key_outlined,
    position: TooltipPosition.top,
  );

  static const serverOracleActions = TourStepContent(
    title: 'Aplicar override o restablecer configuración',
    description:
        'Aplica los cambios en caliente en memoria (registrando tu usuario en auditoría) o restablece el ambiente a su configuración original.',
    icon: Icons.bolt_rounded,
    position: TooltipPosition.top,
  );

  static const serverHistoryFilters = TourStepContent(
    title: 'Búsqueda y filtros de auditoría',
    description:
        'Filtra el historial de rotaciones de credenciales por usuario, ambiente o texto libre, revisa el total de eventos y recarga la lista.',
    icon: Icons.manage_search_rounded,
    position: TooltipPosition.bottom,
  );

  static const serverHistoryList = TourStepContent(
    title: 'Línea de tiempo de auditoría',
    description:
        'Muestra cada cambio o restablecimiento con fecha, responsable, comparativa Antes → Después y opción para revelar contraseñas auditadas.',
    icon: Icons.history_rounded,
    position: TooltipPosition.top,
  );

  static const serverEditorCursor = TourStepContent(
    title: 'Estilo del cursor en editores Monaco',
    description:
        'Personaliza la forma y grosor del cursor (línea, bloque, subrayado) aplicado a todos los editores de código de la aplicación.',
    icon: Icons.text_fields_rounded,
    position: TooltipPosition.top,
  );

  // ── 17. Catálogo de plantillas (PlantillasBrowserDialog) ──────────────────
  static const plantillasFilters = TourStepContent(
    title: 'Buscar, ordenar y cambiar vista',
    description:
        'Busca plantillas por nombre o código, abre el panel lateral de filtros, ordena los resultados, alterna entre cuadrícula o lista y refresca.',
    icon: Icons.search_rounded,
    position: TooltipPosition.bottom,
  );

  static const plantillasSidebar = TourStepContent(
    title: 'Panel lateral de filtros',
    description:
        'Acota el catálogo por alcance (Todas, Mías o Equipo) y filtra por categoría técnica (PL/SQL, Reglas, Consultas, etc.).',
    icon: Icons.filter_alt_outlined,
    shortcut: 'Ctrl+B',
    position: TooltipPosition.bottom,
  );

  static const plantillasList = TourStepContent(
    title: 'Plantillas disponibles y selección',
    description:
        'Haz clic sobre una plantilla para inspeccionarla, doble clic para editarla o usa sus acciones rápidas para copiarla o duplicarla.',
    icon: Icons.auto_awesome_motion_rounded,
    position: TooltipPosition.top,
  );

  static const plantillasInspectorPanel = TourStepContent(
    title: 'Panel inspector y vista previa',
    description:
        'Muestra la descripción, metadatos de auditoría y el código completo de la plantilla seleccionada con acciones directas para copiar, editar o eliminar.',
    icon: Icons.preview_rounded,
    shortcut: 'Ctrl+I',
    position: TooltipPosition.top,
  );

  // ── 17b. Editor de plantilla de código (_PlantillaEditorWindow) ───────────
  static const plantillaEditorMetadata = TourStepContent(
    title: 'Nombre y descripción de la plantilla',
    description:
        'Asigna un nombre claro para encontrar la plantilla rápidamente en el catálogo y una descripción breve de cuándo utilizarla.',
    icon: Icons.badge_outlined,
    position: TooltipPosition.bottom,
  );

  static const plantillaEditorCategory = TourStepContent(
    title: 'Categoría y lenguaje del editor',
    description:
        'Elige la categoría funcional de la plantilla. Esto organiza el catálogo y ajusta automáticamente el resaltado de sintaxis (PL/SQL o JavaScript).',
    icon: Icons.category_outlined,
    position: TooltipPosition.bottom,
  );

  static const plantillaEditorPlaceholders = TourStepContent(
    title: 'Guía de placeholders reutilizables',
    description:
        'Usa marcadores como \${1:variable} o parámetros descriptivos en el código para que al insertar la plantilla se completen rápidamente.',
    icon: Icons.tips_and_updates_outlined,
    position: TooltipPosition.bottom,
  );

  static const plantillaEditorCode = TourStepContent(
    title: 'Editor de código de la plantilla',
    description:
        'Escribe o pega el código fuente con resaltado de sintaxis y autocompletado Monaco. Puedes guardar en cualquier momento con Ctrl+S.',
    icon: Icons.code_rounded,
    shortcut: 'Ctrl+S',
    position: TooltipPosition.top,
  );

  static const plantillaEditorActions = TourStepContent(
    title: 'Guardar, eliminar o cancelar',
    description:
        'Guarda la nueva plantilla en el catálogo compartido, descarta los cambios o elimínala si estás editando una existente.',
    icon: Icons.save_rounded,
    shortcut: 'Ctrl+S',
    position: TooltipPosition.top,
  );

  // ── 18. Gestor de notas Markdown (NotesBrowserDialog) ─────────────────────
  static const notesFilters = TourStepContent(
    title: 'Búsqueda y filtros de notas',
    description:
        'Filtra tus notas por texto, alcance (todas, mías, compartidas), etiquetas o color para encontrar documentación al instante.',
    icon: Icons.filter_list_rounded,
    position: TooltipPosition.bottom,
  );

  static const notesList = TourStepContent(
    title: 'Tarjetas de notas y nueva nota',
    description:
        'Abre una nota para editarla en Markdown, compartirla o fijarla, o crea una nueva nota técnica desde el botón superior.',
    icon: Icons.sticky_note_2_outlined,
    position: TooltipPosition.top,
  );

  // ── 19. Búsqueda rápida de esquema (SchemaCommandPalette) ─────────────────
  static const paletteInput = TourStepContent(
    title: 'Búsqueda instantánea en el esquema',
    description:
        'Escribe parte del nombre de cualquier tabla, paquete, procedimiento, función, vista o trigger y usa ↑/↓ + Enter para abrirlo.',
    icon: Icons.manage_search_rounded,
    shortcut: 'Ctrl+K',
    position: TooltipPosition.bottom,
  );

  static const paletteFilters = TourStepContent(
    title: 'Filtros por tipo de objeto',
    description:
        'Acota los resultados a un tipo específico de objeto Oracle (tablas, paquetes, procedimientos, funciones, vistas, triggers).',
    icon: Icons.category_outlined,
    position: TooltipPosition.bottom,
  );

  static const paletteResults = TourStepContent(
    title: 'Resultados y recientes',
    description:
        'Haz clic o presiona Enter sobre un resultado para abrir su código fuente o definición directamente en una pestaña.',
    icon: Icons.list_alt_rounded,
    position: TooltipPosition.top,
  );

  // ── 20. Configuración de repositorio Git (GitRepositoryConfigDialog) ──────
  static const gitConfigFields = TourStepContent(
    title: 'URL remota, carpeta local y llave SSH',
    description:
        'Indica la URL del repositorio Git, la carpeta local donde se clona y la llave SSH / contraseña si tu repositorio la requiere.',
    icon: Icons.source_outlined,
    position: TooltipPosition.bottom,
  );

  static const gitConfigRemoteUrl = TourStepContent(
    title: 'URL del repositorio remoto',
    description:
        'Especifica la URL HTTPS o SSH del repositorio Git remoto (por ejemplo Azure DevOps o GitHub) donde se enviarán los pases.',
    icon: Icons.cloud_outlined,
    position: TooltipPosition.bottom,
  );

  static const gitConfigLocalPath = TourStepContent(
    title: 'Directorio local y validación Git',
    description:
        'Indica o selecciona la carpeta local del repositorio. El sistema valida automáticamente que contenga un repositorio Git activo.',
    icon: Icons.folder_open_rounded,
    position: TooltipPosition.bottom,
  );

  static const gitConfigAuthSelector = TourStepContent(
    title: 'Método de autorización para Git Push',
    description:
        'Elige cómo autenticar el push remoto: Token PAT personal, Git Credential Manager del sistema (GCM) o llave SSH local.',
    icon: Icons.verified_user_outlined,
    position: TooltipPosition.bottom,
  );

  static const gitConfigAuthToken = TourStepContent(
    title: 'Modo Token PAT (Personal Access Token)',
    description:
        'Ingresa tu usuario opcional y el Token PAT (con botón para mostrar/ocultar) y usa "Comprobar Token" para verificar acceso remoto.',
    icon: Icons.key_rounded,
    position: TooltipPosition.top,
  );

  static const gitConfigAuthSystem = TourStepContent(
    title: 'Modo Sistema / Git Credential Manager',
    description:
        'Delega la autenticación al navegador o al administrador de credenciales de Windows (GCM) y valida la sesión con "Iniciar sesión".',
    icon: Icons.open_in_browser_rounded,
    position: TooltipPosition.top,
  );

  static const gitConfigAuthSsh = TourStepContent(
    title: 'Modo SSH Local',
    description:
        'Utiliza tus llaves SSH configuradas en la máquina (ej. ~/.ssh/id_ed25519) y verifica conectividad remota con "Comprobar acceso SSH".',
    icon: Icons.terminal_rounded,
    position: TooltipPosition.top,
  );

  static const gitConfigActions = TourStepContent(
    title: 'Validar y guardar configuración',
    description:
        'Prueba la conexión contra el repositorio remoto y guarda los parámetros para habilitar los tickets de pase con Git.',
    icon: Icons.check_circle_outline_rounded,
    position: TooltipPosition.top,
  );

  // ── 0. Tarjetas de bienvenida (Paso 1 de cada uno de los 20 scopes) ───────
  static const welcomeMainShell = TourStepContent(
    title: 'Bienvenido a SIRWEB Studio',
    description:
        'Este recorrido te mostrará cada botón de la barra principal para navegar esquemas Oracle, editar procedimientos, ejecutar SQL y gestionar pases.',
    icon: Icons.waving_hand_rounded,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Explora, edita y compila objetos Oracle y procedimientos dinámicos.',
      'Ejecuta consultas SQL, llamadas PL/SQL y compara ambientes.',
      'Gestiona tickets de despliegue, respaldos, notas y plantillas.',
    ],
  );

  static const welcomeSearch = TourStepContent(
    title: 'Búsqueda de procedimientos dinámicos',
    description:
        'Localiza procedimientos dinámicos en cualquier ambiente Oracle usando filtros por código, texto, configuración y favoritos.',
    icon: Icons.search_rounded,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Cambia de ambiente Oracle antes o después de buscar.',
      'Marca favoritos y aplica filtros avanzados por tipo o estado.',
      'Crea un nuevo procedimiento directamente desde la barra superior.',
    ],
  );

  static const welcomeCodeEditor = TourStepContent(
    title: 'Editor de procedimientos dinámicos',
    description:
        'Edita código PL/SQL o JavaScript con Monaco, compila contra Oracle, compara contra otros ambientes y ejecuta pruebas en vivo.',
    icon: Icons.code_rounded,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Compila, guarda, formatea y valida errores en tiempo real.',
      'Consulta InfoDato, InfoEvento, autorizaciones, usos y variables.',
      'Ejecuta el procedimiento, transfiérelo o haz respaldo con un clic.',
    ],
  );

  static const welcomeSqlExecutor = TourStepContent(
    title: 'Ejecutor SQL / PL-SQL',
    description:
        'Hoja de trabajo para ejecutar sentencias SELECT, DML, DDL, bloques PL/SQL y planes de ejecución con control de transacciones.',
    icon: Icons.dataset_outlined,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Ejecuta solo la sentencia actual, todo el script o el Explain Plan.',
      'Controla COMMIT/ROLLBACK, límite de filas y timeout de ejecución.',
      'Guarda scripts locales y reutiliza snippets o plantillas SQL.',
    ],
  );

  static const welcomeObjectSource = TourStepContent(
    title: 'Visor y editor de fuentes Oracle',
    description:
        'Inspecciona, edita y compila paquetes, procedimientos, funciones, triggers, vistas o tipos directamente desde el catálogo Oracle.',
    icon: Icons.data_object_rounded,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Alterna entre Spec y Body en paquetes y recarga desde BD.',
      'Compila, compara contra otro ambiente o transfiere el objeto.',
      'Usa snippets, plantillas, respaldos locales y vista dividida.',
    ],
  );

  static const welcomeSimpleText = TourStepContent(
    title: 'Editor de texto y archivos locales',
    description:
        'Edita archivos SQL, YAML o texto plano con resaltado de sintaxis, ajuste de línea, minimapa y guardado directo en disco.',
    icon: Icons.description_outlined,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Abre, edita y guarda archivos locales con atajos estándar.',
      'Cambia el lenguaje de resaltado, Word Wrap y minimapa.',
      'Localiza el archivo rápidamente en el Explorador de Windows.',
    ],
  );

  static const welcomeSchemaSidebar = TourStepContent(
    title: 'Explorador de esquema Oracle',
    description:
        'Navega por tablas, vistas, paquetes, procedimientos, funciones y triggers del ambiente activo con filtros rápidos y favoritos.',
    icon: Icons.account_tree_outlined,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Cambia el ambiente o refresca el catálogo del esquema.',
      'Filtra por nombre o por tipo de objeto Oracle.',
      'Accede al instante a tus objetos favoritos y recientes.',
    ],
  );

  static const welcomeNewObject = TourStepContent(
    title: 'Asistente de nuevo objeto Oracle',
    description:
        'Crea funciones, procedimientos, paquetes, triggers, tipos o scripts SQL partiendo de una plantilla o desde cero.',
    icon: Icons.library_add_outlined,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Elige el ambiente destino y el tipo de objeto Oracle.',
      'Selecciona una plantilla predefinida o inicia en blanco.',
      'Abre el código listo para editar y compilar.',
    ],
  );

  static const welcomeNewProcedure = TourStepContent(
    title: 'Nuevo procedimiento dinámico',
    description:
        'Configura el código, categoría y contenido inicial para registrar un nuevo procedimiento dinámico en el ambiente seleccionado.',
    icon: Icons.add_box_outlined,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Define el ambiente destino y la configuración (D, P, O, etc.).',
      'Parte desde una plantilla reutilizable o desde un lienzo limpio.',
      'Edita el cuerpo con Monaco antes de crear el registro.',
    ],
  );

  static const welcomeExecutePlsql = TourStepContent(
    title: 'Ejecutar objeto PL/SQL',
    description:
        'Invoca procedimientos, funciones o subprogramas de paquetes Oracle completando sus parámetros y revisando todas las salidas.',
    icon: Icons.play_circle_outline_rounded,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Elige ambiente, objeto y sobrecarga (overload) o usa modo manual.',
      'Completa parámetros como literales o expresiones SQL.',
      'Inspecciona salidas, bloque enviado, firma, traza y consola HTTP.',
    ],
  );

  static const welcomeExecuteDynamic = TourStepContent(
    title: 'Ejecutar procedimiento dinámico',
    description:
        'Prueba el procedimiento dinámico con variables de contexto SIRWEB y analiza su resultado, traza y variables generadas.',
    icon: Icons.bolt_rounded,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Ingresa el contexto de ejecución y campos adicionales.',
      'Ejecuta y exporta el resultado completo en formato JSON.',
      'Revisa salidas, traza, variables dinámicas y consola HTTP.',
    ],
  );

  static const welcomeBatchTransfer = TourStepContent(
    title: 'Transferencia en lote entre ambientes',
    description:
        'Selecciona múltiples procedimientos u objetos Oracle y promuévelos a uno o varios ambientes destino con reporte detallado.',
    icon: Icons.sync_alt_rounded,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Filtra el catálogo, pega una lista de nombres o selecciona en bloque.',
      'Elige los ambientes destino y las opciones de transferencia.',
      'Supervisa el progreso y revisa o exporta los resultados.',
    ],
  );

  static const welcomeBulkBackup = TourStepContent(
    title: 'Respaldo masivo de objetos',
    description:
        'Genera respaldos locales de múltiples procedimientos y objetos Oracle del ambiente seleccionado antes de aplicar cambios.',
    icon: Icons.backup_outlined,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Selecciona el ambiente y filtra los objetos a respaldar.',
      'Configura el formato y carpeta de destino del respaldo.',
      'Ejecuta el proceso y descarga o abre los archivos generados.',
    ],
  );

  static const welcomePasteDiff = TourStepContent(
    title: 'Comparador de texto (Paste Diff)',
    description:
        'Pega dos fragmentos de código o texto para visualizar diferencias línea a línea, aplicar cambios y exportar el resultado.',
    icon: Icons.compare_arrows_rounded,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Alterna entre vista lado a lado, líneas completas y editores.',
      'Intercambia lados, aplica cambios hacia origen/destino o deshaz.',
      'Copia o guarda cualquiera de los textos o el diff unificado.',
    ],
  );

  static const welcomeSchemaDiff = TourStepContent(
    title: 'Comparador de objetos de esquema (Schema Diff)',
    description:
        'Compara el código fuente de procedimientos, funciones, paquetes o tipos entre dos ambientes Oracle, aplica diferencias puntuales y compila directamente.',
    icon: Icons.difference_rounded,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Selecciona ambientes ORIGEN y DESTINO y verifica su estado VALID/INVALID.',
      'Navega entre diferencias (Alt+↑/↓) y aplica hunks o bloques en ambos sentidos.',
      'Edita en vivo, deshaz cambios (Ctrl+Z), haz backup y compila desde la misma ventana.',
    ],
  );

  static const welcomeReverseSql = TourStepContent(
    title: 'Configuración Reverse SQL (.yaml)',
    description:
        'Configura las tablas, tipos de DML, columnas y filtros de extracción para tus scripts Reverse SQL en modo Visual o editando directamente el archivo .yaml.',
    icon: Icons.settings_suggest_rounded,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Alterna entre Formulario Visual y Editor YAML con sincronización bidireccional.',
      'Genera y copia SELECTs de verificación o DML completo desde Oracle.',
      'Carga o guarda archivos .yaml en disco y aplica los cambios directo al ticket.',
    ],
  );

  static const welcomeDeployTickets = TourStepContent(
    title: 'Tickets de despliegue y candidatos',
    description:
        'Gestiona tus fichas de pase locales y la bandeja de Work Items candidatos de Azure DevOps (WIQL) desde un solo lugar. Esta guía recorre ambas pestañas automáticamente.',
    icon: Icons.rocket_launch_outlined,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Tab Tickets y Pases: filtros, agrupación, inspector, hotfix Git y acciones rápidas.',
      'Tab Candidatos (WIQL): consulta Work Items DevOps, crea fichas y nuevos WI.',
      'Sincronización consolidada de estados, certificaciones y comentarios DevOps.',
    ],
  );

  static const welcomeServerConfig = TourStepContent(
    title: 'Configuración de servidor y credenciales',
    description:
        'Administra la URL del backend SIRWEB, credenciales Oracle por ambiente, historial de auditoría y preferencias del editor.',
    icon: Icons.dns_outlined,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Prueba la conectividad del servidor y guarda la URL activa.',
      'Rota credenciales Oracle en caliente por ambiente.',
      'Consulta la auditoría de cambios y ajusta el editor de código.',
    ],
  );

  static const welcomePlantillas = TourStepContent(
    title: 'Catálogo de plantillas de código',
    description:
        'Administra plantillas reutilizables de PL/SQL y procedimientos dinámicos para acelerar el desarrollo del equipo.',
    icon: Icons.auto_awesome_motion_rounded,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Busca por nombre o código y filtra por categoría o alcance.',
      'Crea nuevas plantillas o importa/exporta definiciones.',
      'Previsualiza, copia, duplica o edita cualquier plantilla.',
    ],
  );

  static const welcomePlantillaEditor = TourStepContent(
    title: 'Editor de plantilla de código',
    description:
        'Crea o edita plantillas reutilizables con metadatos, categoría, placeholders y editor Monaco integrado.',
    icon: Icons.bookmark_add_rounded,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Define nombre, categoría y descripción para facilitar la búsqueda.',
      'Escribe código PL/SQL o JavaScript con resaltado de sintaxis.',
      'Guarda al instante con Ctrl+S para compartirla en el catálogo.',
    ],
  );

  static const welcomeNotes = TourStepContent(
    title: 'Gestor de notas rápidas',
    description:
        'Organiza notas técnicas en Markdown, fíjalas para tenerlas a mano y compártelas con tu equipo.',
    icon: Icons.sticky_note_2_outlined,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Filtra tus notas por texto, alcance y ordenamiento.',
      'Alterna entre vista de cuadrícula o lista compacta.',
      'Crea nuevas notas técnicas o abre existentes en un clic.',
    ],
  );

  static const welcomeSchemaPalette = TourStepContent(
    title: 'Búsqueda rápida de esquema',
    description:
        'Encuentra y abre cualquier objeto Oracle del esquema activo directamente desde el teclado sin cambiar de pestaña.',
    icon: Icons.manage_search_rounded,
    shortcut: 'Ctrl+K',
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Escribe parte del nombre para filtrar al instante.',
      'Acota por tipo de objeto (Tabla, Paquete, Procedimiento, etc.).',
      'Usa ↑ / ↓ y Enter para abrir el objeto seleccionado.',
    ],
  );

  static const welcomeGitConfig = TourStepContent(
    title: 'Configuración de repositorio Git',
    description:
        'Vincula el repositorio Git local y remoto utilizado para generar scripts, ramas hotfix y pases de despliegue.',
    icon: Icons.source_outlined,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Define la URL remota, carpeta local y llave SSH si aplica.',
      'Explora el disco para seleccionar rutas sin errores.',
      'Valida la conexión y guarda la configuración.',
    ],
  );

  /// Devuelve el paso de bienvenida asociado a cada [TourScope].
  static TourStepContent welcomeForScope(TourScope scope) {
    switch (scope) {
      case TourScope.mainShell:
        return welcomeMainShell;
      case TourScope.search:
        return welcomeSearch;
      case TourScope.procedureEditor:
        return welcomeCodeEditor;
      case TourScope.sqlExecutor:
        return welcomeSqlExecutor;
      case TourScope.objectSource:
        return welcomeObjectSource;
      case TourScope.simpleTextEditor:
        return welcomeSimpleText;
      case TourScope.schemaSidebar:
        return welcomeSchemaSidebar;
      case TourScope.newObjectWizard:
        return welcomeNewObject;
      case TourScope.reverseSqlConfig:
        return welcomeReverseSql;
      case TourScope.newProcedureDialog:
        return welcomeNewProcedure;
      case TourScope.executePlsql:
        return welcomeExecutePlsql;
      case TourScope.executeDynamicProc:
        return welcomeExecuteDynamic;
      case TourScope.batchTransfer:
        return welcomeBatchTransfer;
      case TourScope.bulkBackup:
        return welcomeBulkBackup;
      case TourScope.pasteDiff:
        return welcomePasteDiff;
      case TourScope.schemaObjectDiff:
        return welcomeSchemaDiff;
      case TourScope.deployTickets:
        return welcomeDeployTickets;
      case TourScope.serverConfig:
        return welcomeServerConfig;
      case TourScope.plantillasBrowser:
        return welcomePlantillas;
      case TourScope.plantillaEditor:
        return welcomePlantillaEditor;
      case TourScope.notesManager:
        return welcomeNotes;
      case TourScope.schemaCommandPalette:
        return welcomeSchemaPalette;
      case TourScope.gitConfig:
        return welcomeGitConfig;
      case TourScope.copilotWorkItem:
        return welcomeCopilotWorkItem;
    }
  }

  // ── Pasos granulares por botón de acción (Fases 2, 3 y 4) ─────────────────

  // Search
  static const searchFavoritesBtn = TourStepContent(
    title: 'Solo favoritos',
    description:
        'Filtra el listado para mostrar únicamente los procedimientos marcados como favoritos en este ambiente.',
    icon: Icons.star_rounded,
    position: TooltipPosition.bottom,
  );

  static const searchRunBtn = TourStepContent(
    title: 'Ejecutar búsqueda',
    description:
        'Lanza la consulta de procedimientos dinámicos con el criterio y los filtros activos.',
    icon: Icons.search_rounded,
    shortcut: 'Enter',
    position: TooltipPosition.bottom,
  );

  static const searchRefreshBtn = TourStepContent(
    title: 'Actualizar resultados',
    description:
        'Vuelve a consultar al servidor para refrescar la lista de procedimientos mostrada.',
    icon: Icons.refresh_rounded,
    position: TooltipPosition.bottom,
  );

  // Code Editor (botones individuales de toolbar)
  static const editorBtnCompile = TourStepContent(
    title: 'Compilar procedimiento',
    description:
        'Compila el código actual contra Oracle para validar sintaxis y errores antes de guardar.',
    icon: Icons.play_arrow_rounded,
    shortcut: 'F9 / Ctrl+B',
    position: TooltipPosition.bottom,
  );

  static const editorBtnSave = TourStepContent(
    title: 'Guardar en Oracle',
    description:
        'Guarda los cambios del procedimiento dinámico en el ambiente Oracle actual.',
    icon: Icons.save_rounded,
    shortcut: 'Ctrl+S',
    position: TooltipPosition.bottom,
  );

  static const editorBtnExecute = TourStepContent(
    title: 'Ejecutar procedimiento',
    description:
        'Abre el ejecutor de procedimientos dinámicos precargado con este procedimiento para probarlo en vivo.',
    icon: Icons.bolt_rounded,
    position: TooltipPosition.bottom,
  );

  static const editorBtnReload = TourStepContent(
    title: 'Recargar desde base de datos',
    description:
        'Descarta cambios locales no guardados y vuelve a leer la versión vigente desde Oracle.',
    icon: Icons.refresh_rounded,
    position: TooltipPosition.bottom,
  );

  static const editorBtnCompare = TourStepContent(
    title: 'Comparar con otro ambiente',
    description:
        'Abre el comparador visual de diferencias (Diff) frente a otro ambiente Oracle.',
    icon: Icons.compare_arrows_rounded,
    position: TooltipPosition.bottom,
  );

  static const editorBtnTransfer = TourStepContent(
    title: 'Transferir a otro ambiente',
    description:
        'Envía y compila este procedimiento hacia uno o varios ambientes Oracle destino.',
    icon: Icons.send_rounded,
    position: TooltipPosition.bottom,
  );

  static const editorBtnBackup = TourStepContent(
    title: 'Respaldo local',
    description:
        'Guarda una copia de respaldo del código actual en disco o permite restaurar versiones previas.',
    icon: Icons.backup_outlined,
    position: TooltipPosition.bottom,
  );

  static const editorBtnFormat = TourStepContent(
    title: 'Formatear código',
    description:
        'Aplica sangría y formato consistente al código PL/SQL o JavaScript del editor.',
    icon: Icons.format_align_left_rounded,
    position: TooltipPosition.bottom,
  );

  static const editorBtnSnippets = TourStepContent(
    title: 'Snippets de usuario',
    description:
        'Abre el gestor de fragmentos reutilizables para insertar bloques frecuentes de código.',
    icon: Icons.code_rounded,
    position: TooltipPosition.bottom,
  );

  static const editorBtnPlantillas = TourStepContent(
    title: 'Plantillas predefinidas',
    description:
        'Consulta e inserta plantillas estándar del equipo dentro del editor actual.',
    icon: Icons.auto_awesome_motion_rounded,
    position: TooltipPosition.bottom,
  );

  static const editorBtnVariables = TourStepContent(
    title: 'Variables dinámicas',
    description:
        'Muestra el panel lateral de variables declaradas y dinámicas detectadas en el procedimiento.',
    icon: Icons.data_array_rounded,
    position: TooltipPosition.bottom,
  );

  static const editorBtnOutline = TourStepContent(
    title: 'Estructura (Outline)',
    description:
        'Despliega el índice navegable de bloques, procedimientos y funciones internas del código.',
    icon: Icons.toc_rounded,
    position: TooltipPosition.bottom,
  );

  static const editorBtnSplit = TourStepContent(
    title: 'Dividir editor (Split)',
    description:
        'Divide la vista en vertical u horizontal para trabajar con dos documentos o secciones en paralelo.',
    icon: Icons.vertical_split_rounded,
    position: TooltipPosition.bottom,
  );

  static const editorBtnUsages = TourStepContent(
    title: 'Buscar usos del procedimiento',
    description:
        'Rastrea en qué productos, garantías, eventos o reglas de negocio se referencia este procedimiento.',
    icon: Icons.hub_outlined,
    shortcut: 'Alt+U',
    position: TooltipPosition.bottom,
  );

  static const editorBtnInfoDato = TourStepContent(
    title: 'Consultar dato (InfoDato)',
    description:
        'Busca códigos y metadatos de datos SIRWEB sin salir del editor.',
    icon: Icons.data_object_rounded,
    shortcut: 'Alt+D',
    position: TooltipPosition.bottom,
  );

  static const editorBtnInfoEvento = TourStepContent(
    title: 'Consultar evento (InfoEvento)',
    description:
        'Inspecciona eventos de negocio SIRWEB y sus definiciones asociadas.',
    icon: Icons.bolt_rounded,
    shortcut: 'Alt+E',
    position: TooltipPosition.bottom,
  );

  static const editorBtnAutorizaciones = TourStepContent(
    title: 'Consultar autorizaciones',
    description:
        'Revisa las autorizaciones de proceso configuradas en el ambiente Oracle actual.',
    icon: Icons.verified_user_outlined,
    shortcut: 'Alt+A',
    position: TooltipPosition.bottom,
  );

  static const editorBtnExecPlsql = TourStepContent(
    title: 'Ejecutar objeto PL/SQL',
    description:
        'Abre el invocador libre de paquetes, procedimientos o funciones PL/SQL.',
    icon: Icons.play_arrow_rounded,
    shortcut: 'Ctrl+Shift+E',
    position: TooltipPosition.bottom,
  );

  static const editorBtnOpenLocal = TourStepContent(
    title: 'Abrir archivo local',
    description:
        'Abre un archivo .sql, .txt o .yaml desde tu equipo en una pestaña del editor.',
    icon: Icons.folder_open_rounded,
    position: TooltipPosition.bottom,
  );

  static const editorBtnSaveLocal = TourStepContent(
    title: 'Guardar como archivo local',
    description:
        'Exporta el contenido actual del editor a un archivo en tu disco local.',
    icon: Icons.save_as_outlined,
    shortcut: 'Ctrl+Shift+S',
    position: TooltipPosition.bottom,
  );

  static const editorBtnTheme = TourStepContent(
    title: 'Tema del editor',
    description:
        'Cambia la paleta de colores de Monaco sin alterar el resto de la aplicación.',
    icon: Icons.palette_outlined,
    position: TooltipPosition.bottom,
  );

  static const editorBtnOptions = TourStepContent(
    title: 'Opciones del editor',
    description:
        'Ajusta preferencias rápidas como minimapa, ajuste de línea, tamaño de fuente y guías visuales.',
    icon: Icons.tune_rounded,
    position: TooltipPosition.bottom,
  );

  // SQL Executor (botones individuales)
  static const sqlBtnRunCurrent = TourStepContent(
    title: 'Ejecutar sentencia actual',
    description:
        'Ejecuta únicamente la consulta o bloque PL/SQL bajo el cursor o la selección activa.',
    icon: Icons.play_arrow_rounded,
    shortcut: 'Ctrl+Enter / F9',
    position: TooltipPosition.bottom,
  );

  static const sqlBtnRunAll = TourStepContent(
    title: 'Ejecutar todo el script',
    description:
        'Ejecuta secuencialmente todas las sentencias presentes en la hoja SQL.',
    icon: Icons.playlist_play_rounded,
    shortcut: 'F5',
    position: TooltipPosition.bottom,
  );

  static const sqlBtnExplain = TourStepContent(
    title: 'Plan de ejecución (Explain Plan)',
    description:
        'Calcula y muestra el plan de ejecución Oracle de la consulta actual para analizar rendimiento.',
    icon: Icons.account_tree_outlined,
    position: TooltipPosition.bottom,
  );

  static const sqlBtnNewFile = TourStepContent(
    title: 'Nuevo archivo SQL',
    description:
        'Limpia o crea un nuevo borrador SQL listo para comenzar una consulta desde cero.',
    icon: Icons.note_add_outlined,
    position: TooltipPosition.bottom,
  );

  static const sqlBtnOpenFile = TourStepContent(
    title: 'Abrir archivo SQL',
    description:
        'Carga un script .sql desde tu equipo local directamente en el editor.',
    icon: Icons.folder_open_rounded,
    position: TooltipPosition.bottom,
  );

  static const sqlBtnSaveFile = TourStepContent(
    title: 'Guardar archivo SQL',
    description:
        'Guarda los cambios en el archivo local actual o solicita una ruta si es nuevo.',
    icon: Icons.save_outlined,
    shortcut: 'Ctrl+S',
    position: TooltipPosition.bottom,
  );

  static const sqlBtnSaveAs = TourStepContent(
    title: 'Guardar como…',
    description:
        'Guarda una copia del script con otro nombre o ubicación en disco.',
    icon: Icons.save_as_outlined,
    position: TooltipPosition.bottom,
  );

  static const sqlBtnReveal = TourStepContent(
    title: 'Mostrar en explorador',
    description:
        'Abre el Explorador de Windows ubicando el archivo SQL guardado.',
    icon: Icons.launch_rounded,
    position: TooltipPosition.bottom,
  );

  static const sqlBtnSnippets = TourStepContent(
    title: 'Snippets SQL',
    description:
        'Inserta tus fragmentos SQL frecuentes para escribir consultas más rápido.',
    icon: Icons.code_rounded,
    position: TooltipPosition.bottom,
  );

  static const sqlBtnPlantillas = TourStepContent(
    title: 'Plantillas SQL',
    description:
        'Explora e inserta plantillas predefinidas de consultas o bloques PL/SQL.',
    icon: Icons.auto_awesome_motion_rounded,
    position: TooltipPosition.bottom,
  );

  static const sqlBtnCommit = TourStepContent(
    title: 'Confirmar transacción (COMMIT)',
    description:
        'Confirma de forma permanente los cambios DML pendientes en la sesión Oracle activa.',
    icon: Icons.check_circle_outline_rounded,
    position: TooltipPosition.bottom,
  );

  static const sqlBtnRollback = TourStepContent(
    title: 'Revertir transacción (ROLLBACK)',
    description:
        'Deshace todos los cambios DML pendientes en la sesión Oracle activa.',
    icon: Icons.undo_rounded,
    position: TooltipPosition.bottom,
  );

  static const sqlBtnClearOutput = TourStepContent(
    title: 'Limpiar resultados',
    description:
        'Limpia la grilla de resultados, mensajes DBMS_OUTPUT y trazas del panel inferior.',
    icon: Icons.cleaning_services_outlined,
    position: TooltipPosition.bottom,
  );

  static const sqlBtnSplit = TourStepContent(
    title: 'Dividir editor SQL',
    description:
        'Divide la hoja SQL en vertical u horizontal para comparar consultas o editar en paralelo.',
    icon: Icons.vertical_split_rounded,
    position: TooltipPosition.bottom,
  );

  static const sqlBtnShortcuts = TourStepContent(
    title: 'Atajos de teclado SQL',
    description:
        'Abre la referencia rápida de combinaciones de teclas disponibles en el ejecutor SQL.',
    icon: Icons.keyboard_outlined,
    shortcut: 'F1',
    position: TooltipPosition.bottom,
  );

  // Simple Text Editor (botones individuales)
  static const simpleTextBtnSave = TourStepContent(
    title: 'Guardar archivo',
    description:
        'Guarda los cambios actuales directamente en el archivo local.',
    icon: Icons.save_outlined,
    shortcut: 'Ctrl+S',
    position: TooltipPosition.bottom,
  );

  static const simpleTextBtnSaveAs = TourStepContent(
    title: 'Guardar como…',
    description: 'Exporta el contenido actual a un nuevo archivo en disco.',
    icon: Icons.save_as_outlined,
    position: TooltipPosition.bottom,
  );

  static const simpleTextBtnLanguage = TourStepContent(
    title: 'Lenguaje de sintaxis',
    description:
        'Cambia el modo de resaltado del editor (SQL, texto plano, YAML, JSON, etc.).',
    icon: Icons.code_rounded,
    position: TooltipPosition.bottom,
  );

  static const simpleTextBtnWordWrap = TourStepContent(
    title: 'Ajuste de línea (Word Wrap)',
    description:
        'Activa o desactiva el ajuste automático de líneas largas al ancho visible.',
    icon: Icons.wrap_text_rounded,
    position: TooltipPosition.bottom,
  );

  static const simpleTextBtnMinimap = TourStepContent(
    title: 'Minimapa',
    description:
        'Muestra u oculta la vista en miniatura del documento en el borde derecho.',
    icon: Icons.map_outlined,
    position: TooltipPosition.bottom,
  );

  static const simpleTextBtnReveal = TourStepContent(
    title: 'Abrir ubicación en explorador',
    description:
        'Muestra el archivo actual directamente en el Explorador de Windows.',
    icon: Icons.folder_open_rounded,
    position: TooltipPosition.bottom,
  );

  // Schema Sidebar (botones individuales)
  static const schemaBtnQuickSearch = TourStepContent(
    title: 'Búsqueda rápida de esquema',
    description:
        'Abre la paleta global para saltar a cualquier objeto Oracle desde el teclado.',
    icon: Icons.manage_search_rounded,
    shortcut: 'Ctrl+K',
    position: TooltipPosition.bottom,
  );

  static const schemaBtnRefresh = TourStepContent(
    title: 'Refrescar esquema',
    description:
        'Recarga desde Oracle la lista de objetos del ambiente seleccionado.',
    icon: Icons.refresh_rounded,
    position: TooltipPosition.bottom,
  );

  static const schemaBtnFilters = TourStepContent(
    title: 'Filtros por tipo de objeto',
    description:
        'Activa o desactiva categorías (Tablas, Vistas, Paquetes, Procedimientos, Funciones, Triggers) para enfocar el árbol.',
    icon: Icons.filter_list_rounded,
    position: TooltipPosition.bottom,
  );

  static const schemaBtnCollapse = TourStepContent(
    title: 'Ocultar panel de esquema',
    description:
        'Colapsa la barra lateral para ganar más espacio horizontal para el editor.',
    icon: Icons.chevron_left_rounded,
    position: TooltipPosition.bottom,
  );

  // Object Source Page (botones individuales)
  static const objBtnReload = TourStepContent(
    title: 'Recargar fuente desde BD',
    description:
        'Vuelve a leer la definición más reciente del objeto directamente desde Oracle.',
    icon: Icons.refresh_rounded,
    position: TooltipPosition.bottom,
  );

  static const objBtnCompile = TourStepContent(
    title: 'Compilar objeto Oracle',
    description:
        'Compila el DDL actual en Oracle y muestra los errores o advertencias en el panel inferior.',
    icon: Icons.play_arrow_rounded,
    shortcut: 'Ctrl+S / F9',
    position: TooltipPosition.bottom,
  );

  static const objBtnCompare = TourStepContent(
    title: 'Comparar con otro ambiente',
    description:
        'Compara el código fuente actual contra la versión existente en otro ambiente Oracle.',
    icon: Icons.compare_arrows_rounded,
    position: TooltipPosition.bottom,
  );

  static const objBtnTransfer = TourStepContent(
    title: 'Transferir objeto',
    description:
        'Promueve y compila este objeto Oracle hacia otro ambiente de destino.',
    icon: Icons.send_rounded,
    position: TooltipPosition.bottom,
  );

  static const objBtnBackup = TourStepContent(
    title: 'Respaldo local',
    description:
        'Crea un respaldo del código fuente actual o restaura una copia previa.',
    icon: Icons.backup_outlined,
    position: TooltipPosition.bottom,
  );

  static const objBtnSnippets = TourStepContent(
    title: 'Snippets de usuario',
    description:
        'Abre tus fragmentos PL/SQL guardados para insertarlos en la definición.',
    icon: Icons.code_rounded,
    position: TooltipPosition.bottom,
  );

  static const objBtnPlantillas = TourStepContent(
    title: 'Plantillas predefinidas',
    description:
        'Explora e inserta plantillas estándar dentro del código fuente del objeto.',
    icon: Icons.auto_awesome_motion_rounded,
    position: TooltipPosition.bottom,
  );

  static const objBtnExport = TourStepContent(
    title: 'Guardar / exportar archivo',
    description:
        'Exporta el código fuente del objeto a un archivo .sql en tu equipo.',
    icon: Icons.save_alt_rounded,
    position: TooltipPosition.bottom,
  );

  static const objBtnNav = TourStepContent(
    title: 'Navegador de subprogramas',
    description:
        'Muestra u oculta el árbol de procedimientos y funciones del paquete o tipo para saltar rápido a cada uno.',
    icon: Icons.account_tree_outlined,
    position: TooltipPosition.bottom,
  );

  static const objBtnFontSize = TourStepContent(
    title: 'Tamaño de fuente',
    description:
        'Aumenta o reduce el tamaño de letra del editor de fuente del objeto.',
    icon: Icons.text_fields_rounded,
    position: TooltipPosition.bottom,
  );

  static const objBtnUndo = TourStepContent(
    title: 'Deshacer',
    description: 'Revierte el último cambio realizado sobre el código fuente.',
    icon: Icons.undo_rounded,
    shortcut: 'Ctrl+Z',
    position: TooltipPosition.bottom,
  );

  static const objBtnRedo = TourStepContent(
    title: 'Rehacer',
    description: 'Reaplica un cambio que fue deshecho recientemente.',
    icon: Icons.redo_rounded,
    shortcut: 'Ctrl+Y',
    position: TooltipPosition.bottom,
  );

  static const objBtnFind = TourStepContent(
    title: 'Buscar en el código',
    description:
        'Abre el buscador interno del editor para localizar texto o expresiones en el objeto.',
    icon: Icons.search_rounded,
    shortcut: 'Ctrl+F',
    position: TooltipPosition.bottom,
  );

  static const objBtnCopy = TourStepContent(
    title: 'Copiar código fuente',
    description:
        'Copia todo el código fuente visible del objeto al portapapeles.',
    icon: Icons.content_copy_outlined,
    position: TooltipPosition.bottom,
  );

  // Ventanas flotantes & Modales (botones de acción individuales)
  static const newObjBtnCreate = TourStepContent(
    title: 'Crear objeto / abrir editor',
    description:
        'Genera la estructura seleccionada y abre el editor listo para completar y compilar el objeto.',
    icon: Icons.check_circle_outline_rounded,
    position: TooltipPosition.top,
  );

  static const newProcBtnCreate = TourStepContent(
    title: 'Crear procedimiento dinámico',
    description:
        'Registra el nuevo procedimiento dinámico en el ambiente seleccionado con el código editado.',
    icon: Icons.check_circle_outline_rounded,
    position: TooltipPosition.top,
  );

  static const execPlsqlBtnClear = TourStepContent(
    title: 'Limpiar valores',
    description:
        'Borra todos los valores ingresados en los parámetros para iniciar una nueva prueba.',
    icon: Icons.cleaning_services_outlined,
    position: TooltipPosition.bottom,
  );

  static const execPlsqlBtnRun = TourStepContent(
    title: 'Ejecutar llamada PL/SQL',
    description:
        'Envía la invocación al ambiente Oracle seleccionado y muestra las salidas y trazas.',
    icon: Icons.play_arrow_rounded,
    position: TooltipPosition.top,
  );

  static const execDynBtnExport = TourStepContent(
    title: 'Exportar ejecución (JSON)',
    description:
        'Guarda en un archivo JSON los parámetros enviados, salidas, traza y variables obtenidas.',
    icon: Icons.save_alt_rounded,
    position: TooltipPosition.bottom,
  );

  static const execDynBtnClear = TourStepContent(
    title: 'Limpiar parámetros',
    description:
        'Restablece todos los campos del contexto de ejecución a sus valores vacíos.',
    icon: Icons.cleaning_services_outlined,
    position: TooltipPosition.bottom,
  );

  static const execDynBtnRun = TourStepContent(
    title: 'Ejecutar procedimiento dinámico',
    description:
        'Ejecuta el procedimiento con el contexto configurado y despliega resultados y diagnóstico.',
    icon: Icons.bolt_rounded,
    position: TooltipPosition.top,
  );

  static const batchBtnPasteList = TourStepContent(
    title: 'Pegar lista de nombres',
    description:
        'Importa y selecciona automáticamente un lote de objetos pegando sus nombres desde el portapapeles.',
    icon: Icons.content_paste_rounded,
    position: TooltipPosition.bottom,
  );

  static const batchBtnRefresh = TourStepContent(
    title: 'Actualizar catálogo',
    description:
        'Recarga la lista de procedimientos u objetos disponibles en el ambiente origen.',
    icon: Icons.refresh_rounded,
    position: TooltipPosition.bottom,
  );

  static const batchBtnExecute = TourStepContent(
    title: 'Ejecutar transferencia',
    description:
        'Inicia la promoción y compilación en lote hacia los ambientes destino seleccionados.',
    icon: Icons.rocket_launch_rounded,
    position: TooltipPosition.top,
  );

  static const backupBtnRefresh = TourStepContent(
    title: 'Actualizar catálogo',
    description:
        'Recarga los objetos del ambiente seleccionado antes de elegir qué respaldar.',
    icon: Icons.refresh_rounded,
    position: TooltipPosition.bottom,
  );

  static const backupBtnExecute = TourStepContent(
    title: 'Iniciar respaldo masivo',
    description:
        'Genera los archivos de respaldo de todos los objetos seleccionados.',
    icon: Icons.backup_rounded,
    position: TooltipPosition.top,
  );

  static const pasteDiffBtnToggleEditors = TourStepContent(
    title: 'Mostrar / ocultar editores',
    description:
        'Colapsa o expande los editores de texto para dar más espacio a la vista de diferencias.',
    icon: Icons.unfold_less_rounded,
    position: TooltipPosition.bottom,
  );

  static const pasteDiffBtnSideBySide = TourStepContent(
    title: 'Vista lado a lado / en línea',
    description:
        'Alterna la comparación entre columnas paralelas o formato unificado.',
    icon: Icons.view_column_outlined,
    position: TooltipPosition.bottom,
  );

  static const pasteDiffBtnSwap = TourStepContent(
    title: 'Intercambiar lados (Swap)',
    description:
        'Invierte el texto del panel izquierdo con el del panel derecho.',
    icon: Icons.swap_horiz_rounded,
    position: TooltipPosition.bottom,
  );

  static const pasteDiffBtnUndo = TourStepContent(
    title: 'Deshacer cambio',
    description:
        'Revierte la última operación aplicada entre los paneles de comparación.',
    icon: Icons.undo_rounded,
    position: TooltipPosition.bottom,
  );

  static const pasteDiffBtnClear = TourStepContent(
    title: 'Limpiar ambos paneles',
    description:
        'Vacía tanto el texto origen como el destino para iniciar una comparación nueva.',
    icon: Icons.delete_sweep_outlined,
    position: TooltipPosition.bottom,
  );

  static const pasteDiffBtnExport = TourStepContent(
    title: 'Copiar / guardar diff',
    description:
        'Copia al portapapeles o guarda en disco el diff unificado y los textos comparados.',
    icon: Icons.save_alt_rounded,
    position: TooltipPosition.bottom,
  );

  static const pasteDiffBtnApplySource = TourStepContent(
    title: 'Aplicar todo al origen',
    description:
        'Copia todas las diferencias del panel destino sobre el texto origen.',
    icon: Icons.arrow_back_rounded,
    position: TooltipPosition.top,
  );

  static const pasteDiffBtnApplyTarget = TourStepContent(
    title: 'Aplicar todo al destino',
    description:
        'Copia todas las diferencias del panel origen sobre el texto destino.',
    icon: Icons.arrow_forward_rounded,
    position: TooltipPosition.top,
  );

  // Schema Object Diff (zonas funcionales)
  static const schemaDiffAmbientes = TourStepContent(
    title: 'Ambientes Origen y Destino',
    description:
        'Elige los dos ambientes Oracle a comparar, revisa el estado VALID/INVALID del objeto en cada uno e intercambia lados con un clic.',
    icon: Icons.swap_horiz_rounded,
    position: TooltipPosition.bottom,
  );

  static const schemaDiffCompareControls = TourStepContent(
    title: 'Comparar y Spec / Body',
    description:
        'Lanza o refresca la comparación contra Oracle. En paquetes con cuerpo, alterna entre Spec y Body sin cerrar la ventana.',
    icon: Icons.compare_arrows_rounded,
    position: TooltipPosition.bottom,
  );

  static const schemaDiffHunkNav = TourStepContent(
    title: 'Navegar y aplicar diferencias',
    description:
        'Recorre cada cambio con ↑/↓ (Alt+↑ / Alt+↓) y aplica el bloque actual o todo el archivo de Origen→Destino o Destino→Origen (Alt+←/→ y Alt+Shift+←/→).',
    icon: Icons.sync_alt_rounded,
    shortcut: 'Alt+↑/↓/←/→',
    position: TooltipPosition.bottom,
  );

  static const schemaDiffViewControls = TourStepContent(
    title: 'Modo de visualización',
    description:
        'Alterna entre ver el código completo o solo las diferencias, cambia entre vista dividida o unificada y muestra u oculta el panel de estructura en paquetes.',
    icon: Icons.view_sidebar_outlined,
    position: TooltipPosition.bottom,
  );

  static const schemaDiffSearchEdit = TourStepContent(
    title: 'Buscar, editar, deshacer y backup',
    description:
        'Busca texto dentro del diff, activa la edición en línea sobre Origen o Destino, revierte operaciones con Deshacer (Ctrl+Z) y descarga backups antes de compilar.',
    icon: Icons.edit_note_outlined,
    shortcut: 'Ctrl+Z',
    position: TooltipPosition.bottom,
  );

  static const schemaDiffCompile = TourStepContent(
    title: 'Compilar en Oracle',
    description:
        'Compila directamente los cambios aplicados sobre el ambiente Origen o Destino. Si estás en modo foco de un procedimiento, sal primero del foco para compilar el paquete completo.',
    icon: Icons.build_outlined,
    position: TooltipPosition.bottom,
  );

  static const schemaDiffSidebar = TourStepContent(
    title: 'Estructura del paquete',
    description:
        'Filtra y salta rápidamente a cualquier procedimiento o función del paquete. Con clic derecho puedes enfocar un único procedimiento o aplicar sus cambios a Origen o Destino.',
    icon: Icons.account_tree_outlined,
    position: TooltipPosition.bottom,
  );

  static const schemaDiffViewer = TourStepContent(
    title: 'Visor de diferencias y acciones',
    description:
        'Inspecciona línea por línea las diferencias entre ambientes, aplica bloques individuales y revisa avisos de réplica, transferencia de objetos faltantes o errores de compilación.',
    icon: Icons.difference_outlined,
    position: TooltipPosition.top,
  );

  // Reverse SQL (.yaml) Config Dialog
  static const reverseSqlScriptName = TourStepContent(
    title: 'Nombre del archivo .yaml',
    description:
        'Define el nombre del script o archivo de configuración (por ejemplo, reverseSql.yaml). El distintivo "Mod." indica cuando existen cambios sin aplicar.',
    icon: Icons.description_outlined,
    position: TooltipPosition.bottom,
  );

  static const reverseSqlModeToggle = TourStepContent(
    title: 'Cambiar entre Visual y YAML',
    description:
        'Alterna libremente entre el formulario visual estructurado y el editor YAML de Monaco. Los cambios se sincronizan automáticamente en ambos sentidos.',
    icon: Icons.dashboard_customize_outlined,
    position: TooltipPosition.bottom,
  );

  static const reverseSqlHeaderActions = TourStepContent(
    title: 'Verificación, DML y archivos .yaml',
    description:
        'Copia SELECTs de verificación o genera el DML completo desde Oracle para todas las tablas, y carga o guarda la configuración en un archivo .yaml local.',
    icon: Icons.data_object_rounded,
    position: TooltipPosition.bottom,
  );

  static const reverseSqlVisualArea = TourStepContent(
    title: 'Formulario visual de tablas',
    description:
        'Filtra por tabla o DML, expande/colapsa tarjetas, agrega nuevas tablas y arrastra para reordenarlas. Dentro de cada tabla configura DML, PK, columnas, split_file, set_columns y filtros.',
    icon: Icons.table_chart_outlined,
    position: TooltipPosition.top,
  );

  static const reverseSqlYamlArea = TourStepContent(
    title: 'Editor de código YAML',
    description:
        'Edita el YAML directamente en Monaco con resaltado de sintaxis. Puedes restaurar la Plantilla Guía o copiar todo el contenido al portapapeles desde su barra superior.',
    icon: Icons.code_rounded,
    position: TooltipPosition.top,
  );

  static const reverseSqlTableHeader = TourStepContent(
    title: 'Cabecera y acciones de tabla',
    description:
        'Arrastra el indicador izquierdo o usa ↑/↓ para definir el orden de ejecución (#1, #2…). Aquí ves el badge DML y si va agrupada o en archivo individual, además de copiar su SELECT de verificación, generar su DML, duplicar o eliminar la tabla.',
    icon: Icons.drag_indicator_rounded,
    position: TooltipPosition.bottom,
  );

  static const reverseSqlTableDml = TourStepContent(
    title: 'Operación DML',
    description:
        'Elige la sentencia SQL a generar: MERGE (inserta o actualiza), INSERT, UPDATE o DELETE. Al cambiar a MERGE o UPDATE con filtros activos, puede detectar automáticamente las columnas modificadas.',
    icon: Icons.sync_alt_rounded,
    position: TooltipPosition.bottom,
  );

  static const reverseSqlTableName = TourStepContent(
    title: 'Nombre de tabla (name)',
    description:
        'Escribe o selecciona el nombre de la tabla Oracle con autocompletado del esquema. Al elegirla se cargan sus columnas automáticamente para asistir filtros y columnas a actualizar.',
    icon: Icons.table_chart_outlined,
    position: TooltipPosition.bottom,
  );

  static const reverseSqlTablePkAdd = TourStepContent(
    title: 'Incluir Primary Key (pk_add)',
    description:
        'Cuando está marcado, completa automáticamente las columnas de la llave primaria en MERGE, UPDATE y DELETE. Si lo desmarcas, puedes elegir Primary Keys específicas o columnas adicionales de búsqueda. No aplica para INSERT.',
    icon: Icons.vpn_key_outlined,
    position: TooltipPosition.bottom,
  );

  static const reverseSqlTableSplitFile = TourStepContent(
    title: 'Archivo individual (split_file)',
    description:
        'Si está activo, genera un archivo SQL separado para esta tabla respetando su posición. Desactivado, la agrupa en un mismo script conjunto con las tablas contiguas sin split.',
    icon: Icons.call_split_rounded,
    position: TooltipPosition.bottom,
  );

  static const reverseSqlTableFilters = TourStepContent(
    title: 'Filtros de extracción (filters)',
    description:
        'Define condiciones WHERE/AND por columna con autocompletado del esquema. Usa el botón de rayo para insertar plantillas rápidas (IS NULL, IS NOT NULL, BETWEEN, LIKE). Sin filtros se extrae toda la tabla.',
    icon: Icons.filter_alt_outlined,
    position: TooltipPosition.bottom,
  );

  static const reverseSqlTableIns = TourStepContent(
    title: 'Valores IN (ins)',
    description:
        'Agrega cláusulas WHERE columna IN (...) indicando la columna y una lista de valores separados por coma (ej. 1, 2, 3 o \'A\', \'B\').',
    icon: Icons.format_list_bulleted_rounded,
    position: TooltipPosition.bottom,
  );

  static const reverseSqlTableNotIns = TourStepContent(
    title: 'Valores NOT IN (not_ins)',
    description:
        'Excluye registros específicos mediante cláusulas WHERE columna NOT IN (...) indicando la columna y los valores a omitir.',
    icon: Icons.do_not_disturb_on_outlined,
    position: TooltipPosition.top,
  );

  static const reverseSqlTableSetColumns = TourStepContent(
    title: 'Valores fijos (set_columns)',
    description:
        'Sobrescribe el valor exportado de columnas puntuales con constantes o expresiones SQL (por ejemplo, \'ACTIVO\', SYSDATE o 1). Las demás columnas conservan el valor de la base de datos.',
    icon: Icons.edit_attributes_rounded,
    position: TooltipPosition.top,
  );

  static const reverseSqlTableExists = TourStepContent(
    title: 'Subconsultas EXISTS (exists)',
    description:
        'Añade una o más condiciones WHERE EXISTS (SELECT 1 FROM …) para filtrar filas según relaciones en otras tablas.',
    icon: Icons.data_object_rounded,
    position: TooltipPosition.bottom,
  );

  static const reverseSqlTableSql = TourStepContent(
    title: 'SQL personalizado (sql)',
    description:
        'Opcionalmente escribe una consulta SELECT en una sola línea para reemplazar la extracción automática por tabla y filtros.',
    icon: Icons.code_rounded,
    position: TooltipPosition.bottom,
  );

  static const reverseSqlTableIgnorePk = TourStepContent(
    title: 'Ignorar PK (ignore_pk)',
    description:
        'Lista de columnas separadas por coma que deben excluirse de la llave primaria al generar el cruce del MERGE/UPDATE o la inserción.',
    icon: Icons.vpn_key_off_outlined,
    position: TooltipPosition.top,
  );

  static const reverseSqlTableColumns = TourStepContent(
    title: 'Columnas a actualizar (columns)',
    description:
        'En MERGE y UPDATE define qué columnas se actualizan si el registro ya existe, con autocompletado separado por comas. El botón de varita detecta automáticamente las columnas modificadas contra el ambiente de referencia.',
    icon: Icons.view_column_outlined,
    position: TooltipPosition.top,
  );

  static const reverseSqlTableOrderBy = TourStepContent(
    title: 'Orden de extracción (order_by)',
    description:
        'Especifica la cláusula ORDER BY para controlar el orden en que se extraen y generan las sentencias (por ejemplo, fe_alta DESC, cd_codigo ASC).',
    icon: Icons.sort_rounded,
    position: TooltipPosition.bottom,
  );

  static const reverseSqlTableLimit = TourStepContent(
    title: 'Límite de filas (limit)',
    description:
        'Restringe la cantidad máxima de registros a extraer desde el ambiente origen. Déjalo vacío para procesar todas las filas que cumplan los filtros.',
    icon: Icons.format_list_numbered_rounded,
    position: TooltipPosition.bottom,
  );

  static const reverseSqlFooterApply = TourStepContent(
    title: 'Aplicar cambios al ticket',
    description:
        'Confirma y guarda la configuración YAML actual en el ticket de despliegue activo, o cancela para descartar las ediciones recientes.',
    icon: Icons.check_circle_outline_rounded,
    position: TooltipPosition.top,
  );

  static const deployBtnNewTicket = TourStepContent(
    title: 'Nuevo ticket de despliegue',
    description:
        'Crea un nuevo ticket de pase y asocia procedimientos, scripts o work items.',
    icon: Icons.add_circle_outline_rounded,
    position: TooltipPosition.bottom,
  );

  static const deployBtnGitConfig = TourStepContent(
    title: 'Configurar repositorio Git',
    description:
        'Abre los ajustes del repositorio Git local/remoto usado para generar branches y commits.',
    icon: Icons.source_outlined,
    position: TooltipPosition.bottom,
  );

  static const deployBtnOpenRepo = TourStepContent(
    title: 'Ir al repositorio remoto',
    description:
        'Abre en el navegador la URL remota del repositorio Git configurado.',
    icon: Icons.public_rounded,
    position: TooltipPosition.bottom,
  );

  static const deployBtnRefresh = TourStepContent(
    title: 'Refrescar tickets',
    description:
        'Vuelve a consultar al servidor la lista actualizada de tickets de despliegue.',
    icon: Icons.refresh_rounded,
    position: TooltipPosition.bottom,
  );

  static const deployBtnSync = TourStepContent(
    title: 'Actualizar / sincronizar',
    description:
        'Refresca la lista de tickets y sincroniza los estados con Azure DevOps.',
    icon: Icons.sync_rounded,
    position: TooltipPosition.bottom,
  );

  static const deployBtnClearFilters = TourStepContent(
    title: 'Limpiar filtros',
    description:
        'Restablece los filtros activos de fechas, texto, usuario y estados.',
    icon: Icons.filter_alt_off_outlined,
    position: TooltipPosition.bottom,
  );

  static const serverBtnPing = TourStepContent(
    title: 'Probar conexión',
    description:
        'Verifica con un ping si la URL del servidor SIRWEB responde correctamente.',
    icon: Icons.wifi_tethering_rounded,
    position: TooltipPosition.top,
  );

  static const serverBtnSave = TourStepContent(
    title: 'Guardar configuración',
    description:
        'Aplica y persiste la URL del servidor o los ajustes realizados.',
    icon: Icons.save_rounded,
    position: TooltipPosition.top,
  );

  static const serverBtnReset = TourStepContent(
    title: 'Restablecer por defecto',
    description:
        'Vuelve a los valores predeterminados de fábrica para la conexión.',
    icon: Icons.restore_rounded,
    position: TooltipPosition.top,
  );

  static const plantillasBtnNew = TourStepContent(
    title: 'Nueva plantilla',
    description:
        'Abre el editor para crear una nueva plantilla reutilizable de código.',
    icon: Icons.add_rounded,
    position: TooltipPosition.bottom,
  );

  static const plantillasBtnImport = TourStepContent(
    title: 'Importar plantilla',
    description:
        'Carga plantillas desde un archivo local para sumarlas a tu catálogo.',
    icon: Icons.file_upload_outlined,
    position: TooltipPosition.bottom,
  );

  static const plantillasBtnInspector = TourStepContent(
    title: 'Mostrar / ocultar inspector',
    description:
        'Alterna el panel lateral de vista previa y detalles de la plantilla seleccionada.',
    icon: Icons.chrome_reader_mode_outlined,
    shortcut: 'Ctrl+I',
    position: TooltipPosition.bottom,
  );

  static const notesBtnNew = TourStepContent(
    title: 'Nueva nota rápida',
    description:
        'Crea una nueva nota técnica en Markdown y guárdala en tu espacio.',
    icon: Icons.add_rounded,
    position: TooltipPosition.bottom,
  );

  static const notesBtnInspector = TourStepContent(
    title: 'Vista previa de la nota',
    description:
        'Muestra u oculta el panel derecho de inspección y acciones rápidas de la nota.',
    icon: Icons.vertical_split_outlined,
    position: TooltipPosition.bottom,
  );

  static const notesBtnRefresh = TourStepContent(
    title: 'Actualizar lista de notas',
    description:
        'Recarga las notas desde el servidor para ver cambios recientes o compartidos.',
    icon: Icons.refresh_rounded,
    position: TooltipPosition.bottom,
  );

  static const gitBtnTest = TourStepContent(
    title: 'Probar repositorio Git',
    description:
        'Valida que la ruta local, el remoto y la autenticación SSH funcionen correctamente.',
    icon: Icons.verified_outlined,
    position: TooltipPosition.top,
  );

  static const gitBtnSave = TourStepContent(
    title: 'Guardar configuración Git',
    description:
        'Guarda los parámetros del repositorio para usarlos en despliegues y ramas hotfix.',
    icon: Icons.save_rounded,
    position: TooltipPosition.top,
  );

  // ── Chat de GitHub Copilot para Work Item ────────────────────────────────
  static const welcomeCopilotWorkItem = TourStepContent(
    title: 'Bienvenido al Chat de Copilot',
    description:
        'Analiza Work Items de Azure DevOps, ejecuta skills y agentes de tu proyecto de operaciones, consulta Oracle vía MCP y conserva memoria técnica por ticket.',
    icon: Icons.auto_awesome_rounded,
    position: TooltipPosition.bottom,
    isWelcome: true,
    highlights: [
      'Ejecuta skills (/find) y agentes cargados dinámicamente desde tu proyecto de operaciones.',
      'Elige el ambiente BD (Desa, Demo, QA, Replica o Prod) y prioriza SirWeb MCP.',
      'Interactúa con tarjetas de selección, lectura por voz (TTS) y memoria por ticket.',
    ],
  );

  static const copilotHeaderControls = TourStepContent(
    title: 'Voz (TTS), configuración y ventana',
    description:
        'Activa o silencia la lectura por voz de las respuestas, abre la configuración de Copilot/MCP para recargar agentes y skills, o minimiza y maximiza la ventana.',
    icon: Icons.tune_rounded,
    position: TooltipPosition.bottom,
  );

  static const copilotContextBar = TourStepContent(
    title: 'Contexto del Work Item y agente activo',
    description:
        'Muestra el Work Item vinculado, el proyecto de operaciones, el selector de agente/orquestador cargado desde disco y el estado de conectividad de los servidores MCP.',
    icon: Icons.hub_outlined,
    position: TooltipPosition.bottom,
  );

  static const copilotQuickActions = TourStepContent(
    title: 'Acciones rápidas y skills',
    description:
        'Lanza análisis predefinidos con un clic (como /find, resumen de riesgos o checklist QA/Prod) usando las instrucciones vigentes del proyecto de operaciones.',
    icon: Icons.bolt_rounded,
    position: TooltipPosition.bottom,
  );

  static const copilotConversation = TourStepContent(
    title: 'Conversación y tarjetas interactivas',
    description:
        'Aquí verás las respuestas en Markdown, trazas de herramientas MCP, tarjetas interactivas de selección (ask-question) y controles para guardar aprendizaje en memoria.',
    icon: Icons.forum_outlined,
    position: TooltipPosition.top,
  );

  static const copilotDbAndMcpControls = TourStepContent(
    title: 'Ambiente BD, motor MCP y modo rápido',
    description:
        'Elige el modo, modelo, nivel de razonamiento y tu ambiente BD preferido (Desa, Demo, QA, Replica o Prod), prioriza SirWeb MCP o alterna el modo rápido sin MCP.',
    icon: Icons.storage_rounded,
    position: TooltipPosition.top,
  );

  static const copilotInputBar = TourStepContent(
    title: 'Compositor de mensajes y comandos',
    description:
        'Escribe preguntas libres o comandos slash (/find, etc.) y presiona Ctrl+Enter o Enviar. Si editas un agente o skill en disco, la configuración se actualiza automáticamente.',
    icon: Icons.send_rounded,
    shortcut: 'Ctrl+Enter',
    position: TooltipPosition.top,
  );
}
