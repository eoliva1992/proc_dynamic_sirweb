# Contrato REST: Eliminar comentario de Work Item en Azure DevOps (`MCPSirweb`)

Este documento especifica el contrato esperado por el cliente Flutter (`AzureDevOpsService.eliminarComentario`) para eliminar un comentario existente de un Work Item de Azure DevOps desde el panel de detalle (`AzureDevOpsWorkItemPanel`) y el diálogo rápido de comentarios (`showAzureDevOpsCommentsDialog`).

---

## Endpoint

- **Método**: `DELETE`
- **Ruta**: `/tools/azure-devops/workitems/{workItemId}/comentarios/{commentId}`
- **Autenticación**: Cabeceras estándar de Azure DevOps:
  - `X-AzDo-Pat: <pat>` (modo PAT)
  - `X-AzDo-Bearer: <token>` (modo Entra ID Bearer)
- **Accept**: `application/json`

---

## Path & Query Parameters

### Path Parameters

| Parámetro | Tipo | Requerido | Descripción |
|-----------|------|-----------|-------------|
| `workItemId` | `int` | Sí | ID del Work Item en Azure DevOps. |
| `commentId` | `int` | Sí | ID numérico del comentario a eliminar (`> 0`). |

### Query Parameters

| Parámetro | Tipo | Requerido | Descripción |
|-----------|------|-----------|-------------|
| `usuarioEjecuta` | `string` | Sí | Usuario normalizado sin dominio en minúsculas (ej. `eoliva`) para auditoría y notificaciones. |
| `ticketDespliegueId` | `string` | No | ID del ticket de despliegue local asociado, si existe. |
| `notificarInvolucrados` | `bool` | No (default `true`) | Indica si MCPSirweb debe emitir notificación SignalR (`EliminarComentarioWorkItem`) a involucrados tras eliminar el comentario. |

---

## Response Body (`ToolResult`)

### Éxito (`200 OK` o `204 No Content`)

El cliente acepta tanto `204 No Content` (cuerpo vacío) como `200 OK` con el envelope estándar `ToolResult`:

```json
{
  "success": true,
  "message": "Comentario #42 eliminado exitosamente."
}
```

### Errores esperados

- **`401 Unauthorized` / `403 Forbidden`**: Credenciales expiradas o usuario sin permisos para eliminar el comentario (ej. comentario de otro autor sin rol de administrador).
  ```json
  {
    "success": false,
    "error": "No tienes permisos para eliminar este comentario en Azure DevOps."
  }
  ```
- **`404 Not Found`**: Work Item o comentario no encontrado (o ya eliminado).
  ```json
  {
    "success": false,
    "error": "No se encontró el comentario #42 en el Work Item #339737."
  }
  ```

---

## Endpoint subyacente de Azure DevOps REST API

MCPSirweb delega la eliminación al endpoint oficial de Azure DevOps Work Item Tracking Comments:

```http
DELETE https://dev.azure.com/{organization}/{project}/_apis/wit/workItems/{workItemId}/comments/{commentId}?api-version=7.1-preview.4
```

- Azure DevOps retorna `204 No Content` cuando el comentario es eliminado correctamente.
- Azure DevOps valida automáticamente que el usuario autenticado sea el autor del comentario o tenga permisos de administración del proyecto/equipo.
