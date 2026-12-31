# Contrato REST: Historial y Participantes de Work Item en Azure DevOps (`MCPSirweb`)

Este documento especifica el contrato esperado por el cliente Flutter (`AzureDevOpsService.getWorkItemHistory`) para mostrar **quiénes han participado** y el **historial completo de revisiones/cambios** de un Work Item en `AzureDevOpsWorkItemPanel`.

---

## Endpoint

- **Método**: `GET`
- **Ruta**: `/tools/azure-devops/workitems/{workItemId}/historial`
- **Autenticación**: Cabeceras estándar de Azure DevOps:
  - `X-AzDo-Pat: <pat>` (modo PAT)
  - `X-AzDo-Bearer: <token>` (modo Entra ID Bearer)
- **Accept**: `application/json`

---

## Path & Query Parameters

### Path Parameters

| Parámetro | Tipo | Requerido | Descripción |
|-----------|------|-----------|-------------|
| `workItemId` | `int` | Sí | ID numérico del Work Item en Azure DevOps. |

### Query Parameters

| Parámetro | Tipo | Requerido | Descripción |
|-----------|------|-----------|-------------|
| `top` | `int` | No (default `100`, máx. `200`) | Cantidad máxima de revisiones/updates a devolver. |

---

## Response Body (`ToolResult`)

### Éxito (`200 OK`)

```json
{
  "success": true,
  "data": {
    "workItemId": 339737,
    "totalUpdates": 3,
    "participants": [
      {
        "displayName": "Elvis Oliva",
        "email": "eoliva@humano.com.do",
        "roles": ["Creador", "Cambió estado", "Editó"],
        "eventCount": 2,
        "lastActivityDate": "2026-12-20T15:30:00Z"
      },
      {
        "displayName": "Juan Pérez",
        "email": "jperez@humano.com.do",
        "roles": ["Asignado", "Cambió estado"],
        "eventCount": 1,
        "lastActivityDate": "2026-12-21T10:05:00Z"
      }
    ],
    "updates": [
      {
        "id": 3,
        "rev": 3,
        "revisedBy": "Juan Pérez",
        "revisedByEmail": "jperez@humano.com.do",
        "revisedDate": "2026-12-21T10:05:00Z",
        "changes": [
          {
            "fieldReferenceName": "System.State",
            "displayName": "Estado",
            "oldValue": "Desarrollo",
            "newValue": "Prueba"
          },
          {
            "fieldReferenceName": "System.AssignedTo",
            "displayName": "Asignado a",
            "oldValue": "Elvis Oliva",
            "newValue": "Juan Pérez"
          }
        ],
        "relationsAdded": ["Work Item #340100"],
        "relationsRemoved": [],
        "comment": "Listo para validación en QA."
      }
    ]
  }
}
```

> **Compatibilidad:** el cliente también acepta `participantes` / `historial` / `fields` (mapa crudo de Azure DevOps) o una lista directa de updates si el backend devuelve ese formato.

### Errores esperados

- **`401 Unauthorized` / `403 Forbidden`**: Credenciales expiradas o insuficientes.
- **`404 Not Found`**: Work Item inexistente o sin acceso.

---

## Endpoint subyacente de Azure DevOps REST API

MCPSirweb consulta el endpoint oficial de Work Item Tracking Updates:

```http
GET https://dev.azure.com/{organization}/{project}/_apis/wit/workItems/{workItemId}/updates?$top={top}&api-version=7.1
```

Notas de mapeo desde Azure DevOps:
- `revisedBy` viene como objeto `IdentityRef` (`displayName`, `uniqueName`) → mapear a `revisedBy` y `revisedByEmail`.
- `revisedDate` en Azure DevOps puede ser `9999-01-01T00:00:00Z` en la última revisión; en ese caso usar `fields["System.ChangedDate"].newValue` como `revisedDate`.
- Para cada entrada de `fields`: omitir campos puramente técnicos (`System.Rev`, `System.Watermark`, `System.AuthorizedDate`, `System.RevisedDate`, `System.ChangedDate`, `System.PersonId`) si no aportan valor, y convertir valores `IdentityRef` (`displayName` / `uniqueName`) a texto legible.
- Consolidar `participants` deduplicando por correo (o nombre) y acumulando roles (`Creador`, `Asignado`, `Cambió estado`, `Editó`, `Comentó`), `eventCount` y `lastActivityDate`.

---

## Prompt listo para Copilot en `MCPSirweb`

```text
Agrega el endpoint `GET /tools/azure-devops/workitems/{workItemId}/historial` para consultar el historial de revisiones (updates) y las personas que han participado en un Work Item de Azure DevOps.

Requisitos:
1. Ruta: `GET /tools/azure-devops/workitems/{workItemId}/historial?top=100` (aceptando las cabeceras estándar `X-AzDo-Pat` / `X-AzDo-Bearer` y devolviendo el envelope estándar `ToolResult`).
2. Llama a la API oficial de Azure DevOps:
   `GET https://dev.azure.com/{organization}/{project}/_apis/wit/workItems/{workItemId}/updates?$top={top}&api-version=7.1`
3. Por cada update:
   - Extrae `id`, `rev`, `revisedBy` (`displayName`), `revisedByEmail` (`uniqueName`) y `revisedDate` (si `revisedDate` es `9999-01-01...`, toma `fields["System.ChangedDate"].newValue`).
   - Convierte `fields` en `changes`: `[{ fieldReferenceName, displayName, oldValue, newValue }]`, convirtiendo objetos `IdentityRef` a texto legible (`displayName`) y omitiendo ruido interno (`System.Rev`, `System.Watermark`, `System.AuthorizedDate`, `System.RevisedDate`, `System.PersonId`).
   - Extrae `relationsAdded` y `relationsRemoved` si existen en `relations.added` / `relations.removed`.
   - Extrae `comment` desde `fields["System.History"].newValue` cuando exista.
4. Consolida `participants` deduplicando por correo (o nombre) con `{ displayName, email, roles, eventCount, lastActivityDate }` (roles: `Creador`, `Asignado`, `Cambió estado`, `Editó`, `Comentó`).
5. Devuelve `data: { workItemId, totalUpdates, participants, updates }` (ordenado del más reciente al más antiguo) y agrega pruebas unitarias.
```
