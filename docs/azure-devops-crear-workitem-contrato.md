# Contrato REST: Crear Work Item en Azure DevOps (`MCPSirweb`)

Este documento especifica el contrato esperado por el cliente Flutter (`AzureDevOpsService.crearWorkItem`) para crear un nuevo Work Item en Azure DevOps desde la pestaña **Candidatos (WIQL)**.

---

## Endpoint

- **Método**: `POST`
- **Ruta**: `/tools/azure-devops/workitems`
- **Autenticación**: Cabeceras estándar de Azure DevOps:
  - `X-AzDo-Pat: <pat>` (modo PAT)
  - `X-AzDo-Bearer: <token>` (modo Entra ID Bearer)
- **Content-Type**: `application/json`

---

## Request Body (JSON)

El cliente omite automáticamente los campos opcionales nulos o vacíos.

```json
{
  "workItemType": "Product Backlog Item",
  "titulo": "Ajustar validación de pólizas en SirWeb",
  "usuarioEjecuta": "eoliva",
  "project": "App_Intermediarios",
  "descripcion": "<p>Detalle del cambio en HTML (convertido desde Markdown)</p>",
  "asignadoA": "eoliva@humano.com.do",
  "estadoInicial": "Nuevo",
  "prioridad": 2,
  "tags": "SirWeb, Pase, QA",
  "iterationPath": "App_Intermediarios\\Sprint 50",
  "areaPath": "App_Intermediarios\\Desarrollo",
  "parentWorkItemId": 339000,
  "camposAdicionalesJson": {
    "Custom.Ambiente": "QA",
    "Microsoft.VSTS.Common.AcceptanceCriteria": "<p>Criterio 1</p>"
  },
  "comentario": "Nota opcional para el historial",
  "notificarInvolucrados": true
}
```

### Detalle de campos

| Campo | Tipo | Requerido | Descripción |
|-------|------|-----------|-------------|
| `workItemType` | `string` | Sí | Tipo de Work Item en Azure DevOps (ej. `Product Backlog Item`, `Solicitud Mesa Ayuda`, `Bug`, `Impediment`, `Task`). |
| `titulo` | `string` | Sí | Título del Work Item (`System.Title`). |
| `usuarioEjecuta` | `string` | Sí | Usuario normalizado sin dominio en minúsculas (ej. `eoliva`) para auditoría y notificaciones. |
| `project` | `string` | No (default `SirWeb`) | Proyecto de Azure DevOps donde se creará el Work Item. |
| `notificarInvolucrados` | `bool` | No (default `true`) | Indica si MCPSirweb debe emitir notificación en tiempo real a involucrados. |
| `descripcion` | `string` | No | Descripción (`System.Description`). El cliente envía HTML generado desde Markdown cuando hay contenido. |
| `asignadoA` | `string` | No | Correo o nombre de usuario para `System.AssignedTo`. |
| `estadoInicial` | `string` | No | Estado inicial (`System.State`). Si se omite, Azure DevOps aplica el estado inicial por defecto del tipo. |
| `prioridad` | `int` | No | Prioridad numérica (`Microsoft.VSTS.Common.Priority`, usualmente `1` a `4`). |
| `tags` | `string` | No | Lista de etiquetas separadas por coma (`System.Tags`). |
| `iterationPath` | `string` | No | Ruta de iteración / sprint (`System.IterationPath`). |
| `areaPath` | `string` | No | Ruta de área (`System.AreaPath`). |
| `parentWorkItemId` | `int` | No | ID de Work Item padre para crear relación `System.LinkTypes.Hierarchy-Reverse`. |
| `camposAdicionalesJson` | `object` | No | Mapa clave-valor de campos adicionales/personalizados de Azure DevOps (`referenceName -> value`). |
| `comentario` | `string` | No | Nota opcional para registrar en el historial al crear el Work Item. |

---

## Response Body (`ToolResult`)

### Éxito (`200 OK` o `201 Created`)

Retorna el mismo contrato `AzureDevOpsWorkItemSummary` usado por `cambiarEstado` y `actualizarWorkItem`:

```json
{
  "success": true,
  "message": "Work Item #348120 creado correctamente.",
  "data": {
    "id": 348120,
    "rev": 1,
    "workItemType": "Product Backlog Item",
    "title": "Ajustar validación de pólizas en SirWeb",
    "state": "Nuevo",
    "reason": "New backlog item",
    "assignedTo": "Elvis Oliva",
    "assignedToEmail": "eoliva@humano.com.do",
    "createdBy": "Elvis Oliva",
    "createdByEmail": "eoliva@humano.com.do",
    "iterationPath": "SirWeb\\Sprint 50",
    "areaPath": "SirWeb\\Desarrollo",
    "priority": 2,
    "tags": ["SirWeb", "Pase", "QA"],
    "createdDate": "2026-12-07T15:30:00Z",
    "changedDate": "2026-12-07T15:30:00Z",
    "webUrl": "https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/348120",
    "tieneTicketDespliegueLocal": false,
    "ticketsDespliegueIds": []
  }
}
```

### Errores esperados

- **`401` / `403`** o `ToolResult` con `"success": false` y mensaje de credencial inválida/expirada → el cliente dispara `AzureDevOpsAuthDialog` para renovar credenciales sin perder el formulario.
- **`400`** o `ToolResult` con `"success": false` y `"error": "..."` → el cliente muestra el error inline en el paso de confirmación y en `AppToast.error`.

---

## Catálogo de Tipos de Work Item por Proyecto

El asistente guiado y los selectores de filtros consultan los tipos de Work Item (junto con sus estados válidos) disponibles para un proyecto de Azure DevOps.

- **Método**: `GET`
- **Ruta**: `/tools/azure-devops/workitem-types`
- **Tool MCP equivalente**: `consultar_tipos_work_item_azure_devops` (`ConsultarTiposWorkItemAzureDevOps`)
- **Autenticación**: `X-AzDo-Pat` o `X-AzDo-Bearer`

### Query Parameters

| Parámetro | Tipo | Requerido | Default | Descripción |
| :--- | :--- | :---: | :--- | :--- |
| `project` | `string` | No | `SirWeb` | Nombre del proyecto de Azure DevOps. |
| `incluirDeshabilitados` | `bool` | No | `false` | Si es `true`, incluye tipos con `"isDisabled": true`. |

### Response Body (`ToolResult`)

Acepta una lista de objetos (contrato oficial de MCPSirweb) o una lista de strings simples:

```json
{
  "success": true,
  "message": "Se encontraron 4 tipos de Work Item para el proyecto 'SirWeb'.",
  "data": [
    {
      "name": "Product Backlog Item",
      "referenceName": "Microsoft.VSTS.WorkItemTypes.ProductBacklogItem",
      "description": "Tracks an activity the user will be able to perform.",
      "color": "009CCC",
      "iconUrl": "https://dev.azure.com/...",
      "isDisabled": false,
      "project": "SirWeb",
      "states": [
        { "name": "New", "color": "b2b2b2", "category": "Proposed" },
        { "name": "Approved", "color": "b2b2b2", "category": "Proposed" },
        { "name": "Committed", "color": "007acc", "category": "InProgress" },
        { "name": "Done", "color": "339933", "category": "Completed" }
      ]
    },
    {
      "name": "Bug",
      "referenceName": "Microsoft.VSTS.WorkItemTypes.Bug",
      "description": "Describes a divergence between required and actual behavior.",
      "color": "CC293D",
      "iconUrl": "https://dev.azure.com/...",
      "isDisabled": false,
      "project": "SirWeb",
      "states": [
        { "name": "New", "color": "b2b2b2", "category": "Proposed" },
        { "name": "Done", "color": "339933", "category": "Completed" }
      ]
    }
  ]
}
```

- Los elementos con `"isDisabled": true` son filtrados cuando `incluirDeshabilitados=false` y conservados cuando `incluirDeshabilitados=true`.
- La caché en memoria del cliente se segmenta por `(project, incluirDeshabilitados)`.
- Cuando el tipo seleccionado trae `states` poblado, el asistente y los filtros de Candidatos/Fichas reutilizan directamente esos estados válidos sin realizar una llamada adicional a `/workitem-states`. Si el endpoint falla o no está disponible, el cliente utiliza el respaldo local.

---

## Catálogo de Proyectos Disponibles

- **Método**: `GET`
- **Ruta**: `/tools/azure-devops/projects`
- **Tool MCP equivalente**: `consultar_proyectos_azure_devops` (`ConsultarProyectosAzureDevOps`)
- **Query Parameters**:
  - `stateFilter` (`string`, default `"wellFormed"`): `wellFormed` | `all` | `createPending` | `deleting` | `new`
  - `top` (`int`, default `200`, rango `1–500`)
- Sin caché global porque depende de los permisos del usuario autenticado. Retorna `data` ordenado alfabéticamente por `name`.

---

## Soporte Multi-Proyecto en Consultas Existentes

Los siguientes endpoints aceptan el query param opcional `project` (default `SirWeb`):

- `GET /tools/azure-devops/workitems-pase?project=<proyecto>&estados=...&workItemTypes=...`
- `GET /tools/azure-devops/workitem-states?project=<proyecto>&workItemTypes=...` (caché del cliente segmentada por `(project, workItemTypes)`).
