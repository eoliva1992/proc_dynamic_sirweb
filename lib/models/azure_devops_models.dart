// Modelos de dominio para la integración con Azure DevOps vía MCPSirweb.
// Siguen exactamente el contrato REST `/tools/azure-devops/*`.

enum AzureDevOpsAuthMode {
  pat,
  bearer;

  String get storageValue => name;

  String get headerName =>
      this == AzureDevOpsAuthMode.bearer ? 'X-AzDo-Bearer' : 'X-AzDo-Pat';

  String get label => this == AzureDevOpsAuthMode.bearer
      ? 'Token Entra ID (Bearer)'
      : 'Personal Access Token (PAT)';

  static AzureDevOpsAuthMode fromStorage(String? value) {
    if (value?.toLowerCase() == 'bearer') {
      return AzureDevOpsAuthMode.bearer;
    }
    return AzureDevOpsAuthMode.pat;
  }
}

class AzureDevOpsCredentials {
  final AzureDevOpsAuthMode mode;
  final String token;

  const AzureDevOpsCredentials({required this.mode, required this.token});

  bool get isConfigured => token.trim().isNotEmpty;

  String get headerName => mode.headerName;

  Map<String, String> toHeaders() {
    final trimmed = token.trim();
    if (trimmed.isEmpty) return const {};
    return {headerName: trimmed};
  }
}

class AzureDevOpsAuthContext {
  final String scheme;
  final String source;
  final String? displayName;
  final String? email;

  const AzureDevOpsAuthContext({
    required this.scheme,
    required this.source,
    this.displayName,
    this.email,
  });

  factory AzureDevOpsAuthContext.fromJson(Map<String, dynamic> json) {
    return AzureDevOpsAuthContext(
      scheme: _readString(json, ['scheme', 'Scheme']) ?? '',
      source: _readString(json, ['source', 'Source']) ?? '',
      displayName: _readNullableString(json, ['displayName', 'DisplayName']),
      email: _readNullableString(json, ['email', 'Email']),
    );
  }

  String get displayLabel {
    final name = displayName?.trim() ?? '';
    if (name.isNotEmpty) return name;
    final mail = email?.trim() ?? '';
    if (mail.isNotEmpty) return mail;
    return 'Conectado';
  }
}

class AzureDevOpsWorkItemSummary {
  final int id;
  final int rev;
  final String? project;
  final String workItemType;
  final String title;
  final String state;
  final String? reason;
  final String? assignedTo;
  final String? assignedToEmail;
  final String? createdBy;
  final String? createdByEmail;
  final String? iterationPath;
  final String? areaPath;
  final int? priority;
  final List<String> tags;
  final String? createdDate;
  final String? changedDate;
  final String? webUrl;
  final bool tieneTicketDespliegueLocal;
  final List<String> ticketsDespliegueIds;

  const AzureDevOpsWorkItemSummary({
    required this.id,
    required this.rev,
    this.project,
    required this.workItemType,
    required this.title,
    required this.state,
    this.reason,
    this.assignedTo,
    this.assignedToEmail,
    this.createdBy,
    this.createdByEmail,
    this.iterationPath,
    this.areaPath,
    this.priority,
    this.tags = const [],
    this.createdDate,
    this.changedDate,
    this.webUrl,
    this.tieneTicketDespliegueLocal = false,
    this.ticketsDespliegueIds = const [],
  });

  factory AzureDevOpsWorkItemSummary.fromJson(Map<String, dynamic> json) {
    return AzureDevOpsWorkItemSummary(
      id: _readInt(json, ['id', 'Id']) ?? 0,
      rev: _readInt(json, ['rev', 'Rev']) ?? 0,
      project: _readNullableString(json, [
        'project',
        'Project',
        'teamProject',
        'TeamProject',
      ]),
      workItemType:
          _readString(json, ['workItemType', 'WorkItemType']) ?? 'Work Item',
      title: _readString(json, ['title', 'Title']) ?? '',
      state: _readString(json, ['state', 'State']) ?? '',
      reason: _readNullableString(json, ['reason', 'Reason']),
      assignedTo: _readNullableString(json, ['assignedTo', 'AssignedTo']),
      assignedToEmail: _readNullableString(json, [
        'assignedToEmail',
        'AssignedToEmail',
      ]),
      createdBy: _readNullableString(json, ['createdBy', 'CreatedBy']),
      createdByEmail: _readNullableString(json, [
        'createdByEmail',
        'CreatedByEmail',
      ]),
      iterationPath: _readNullableString(json, [
        'iterationPath',
        'IterationPath',
      ]),
      areaPath: _readNullableString(json, ['areaPath', 'AreaPath']),
      priority: _readInt(json, ['priority', 'Priority']),
      tags: _readStringList(json, ['tags', 'Tags']),
      createdDate: _readNullableString(json, ['createdDate', 'CreatedDate']),
      changedDate: _readNullableString(json, ['changedDate', 'ChangedDate']),
      webUrl: _readNullableString(json, ['webUrl', 'WebUrl']),
      tieneTicketDespliegueLocal: _readBool(json, [
        'tieneTicketDespliegueLocal',
        'TieneTicketDespliegueLocal',
      ]),
      ticketsDespliegueIds: _readStringList(json, [
        'ticketsDespliegueIds',
        'TicketsDespliegueIds',
      ]),
    );
  }

  /// Serialización completa para caché local (round-trip con [AzureDevOpsWorkItemSummary.fromJson]).
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'rev': rev,
      if (project != null) 'project': project,
      'workItemType': workItemType,
      'title': title,
      'state': state,
      if (reason != null) 'reason': reason,
      if (assignedTo != null) 'assignedTo': assignedTo,
      if (assignedToEmail != null) 'assignedToEmail': assignedToEmail,
      if (createdBy != null) 'createdBy': createdBy,
      if (createdByEmail != null) 'createdByEmail': createdByEmail,
      if (iterationPath != null) 'iterationPath': iterationPath,
      if (areaPath != null) 'areaPath': areaPath,
      if (priority != null) 'priority': priority,
      'tags': tags,
      if (createdDate != null) 'createdDate': createdDate,
      if (changedDate != null) 'changedDate': changedDate,
      if (webUrl != null) 'webUrl': webUrl,
      'tieneTicketDespliegueLocal': tieneTicketDespliegueLocal,
      'ticketsDespliegueIds': ticketsDespliegueIds,
    };
  }

  AzureDevOpsWorkItemSummary copyWith({
    int? id,
    int? rev,
    String? project,
    String? workItemType,
    String? title,
    String? state,
    String? reason,
    String? assignedTo,
    String? assignedToEmail,
    String? createdBy,
    String? createdByEmail,
    String? iterationPath,
    String? areaPath,
    int? priority,
    List<String>? tags,
    String? createdDate,
    String? changedDate,
    String? webUrl,
    bool? tieneTicketDespliegueLocal,
    List<String>? ticketsDespliegueIds,
  }) {
    return AzureDevOpsWorkItemSummary(
      id: id ?? this.id,
      rev: rev ?? this.rev,
      project: project ?? this.project,
      workItemType: workItemType ?? this.workItemType,
      title: title ?? this.title,
      state: state ?? this.state,
      reason: reason ?? this.reason,
      assignedTo: assignedTo ?? this.assignedTo,
      assignedToEmail: assignedToEmail ?? this.assignedToEmail,
      createdBy: createdBy ?? this.createdBy,
      createdByEmail: createdByEmail ?? this.createdByEmail,
      iterationPath: iterationPath ?? this.iterationPath,
      areaPath: areaPath ?? this.areaPath,
      priority: priority ?? this.priority,
      tags: tags ?? this.tags,
      createdDate: createdDate ?? this.createdDate,
      changedDate: changedDate ?? this.changedDate,
      webUrl: webUrl ?? this.webUrl,
      tieneTicketDespliegueLocal:
          tieneTicketDespliegueLocal ?? this.tieneTicketDespliegueLocal,
      ticketsDespliegueIds: ticketsDespliegueIds ?? this.ticketsDespliegueIds,
    );
  }

  /// Indica si el estado actual del Work Item corresponde a un estado terminal
  /// o no apto para crear una nueva ficha de pase (eliminado, cancelado,
  /// rechazado, cerrado o hecho/completado).
  bool get isClosedOrRemovedState =>
      isAzureDevOpsBlockedForDeployTicketState(state);
}

/// Evalúa si un estado de Work Item en Azure DevOps corresponde a un estado
/// terminal o bloqueado para crear una nueva ficha de pase.
bool isAzureDevOpsBlockedForDeployTicketState(String state) {
  final normalized = _normalizeStateToken(state);
  if (normalized.isEmpty) return false;
  const exactBlocked = <String>{
    'removed',
    'eliminado',
    'eliminada',
    'deleted',
    'cancelado',
    'cancelada',
    'cancelled',
    'canceled',
    'rechazado',
    'rechazada',
    'rejected',
    'cerrado',
    'cerrada',
    'closed',
    'hecho',
    'done',
    'completado',
    'completada',
    'completed',
  };
  if (exactBlocked.contains(normalized)) return true;
  return normalized.contains('removed') ||
      normalized.contains('eliminad') ||
      normalized.contains('deleted') ||
      normalized.contains('cancelad') ||
      normalized.contains('canceled') ||
      normalized.contains('cancelled') ||
      normalized.contains('rechazad') ||
      normalized.contains('rejected') ||
      normalized.contains('cerrad') ||
      normalized.contains('closed') ||
      normalized.contains('completad') ||
      normalized.contains('completed') ||
      RegExp(r'\b(hecho|done)\b').hasMatch(normalized);
}

String _normalizeStateToken(String raw) {
  return raw
      .trim()
      .toLowerCase()
      .replaceAll('á', 'a')
      .replaceAll('é', 'e')
      .replaceAll('í', 'i')
      .replaceAll('ó', 'o')
      .replaceAll('ú', 'u')
      .replaceAll('ü', 'u');
}

class AzureDevOpsComment {
  final int id;
  final String text;
  final String? createdBy;
  final String? createdByEmail;
  final String? createdDate;
  final String? modifiedDate;

  const AzureDevOpsComment({
    required this.id,
    required this.text,
    this.createdBy,
    this.createdByEmail,
    this.createdDate,
    this.modifiedDate,
  });

  factory AzureDevOpsComment.fromJson(Map<String, dynamic> json) {
    return AzureDevOpsComment(
      id: _readInt(json, ['id', 'Id']) ?? 0,
      text: _readString(json, ['text', 'Text']) ?? '',
      createdBy: _readNullableString(json, ['createdBy', 'CreatedBy']),
      createdByEmail: _readNullableString(json, [
        'createdByEmail',
        'CreatedByEmail',
      ]),
      createdDate: _readNullableString(json, ['createdDate', 'CreatedDate']),
      modifiedDate: _readNullableString(json, ['modifiedDate', 'ModifiedDate']),
    );
  }
}

class AzureDevOpsWorkItemRelation {
  final String rel;
  final String url;
  final String? title;

  const AzureDevOpsWorkItemRelation({
    required this.rel,
    required this.url,
    this.title,
  });

  factory AzureDevOpsWorkItemRelation.fromJson(Map<String, dynamic> json) {
    return AzureDevOpsWorkItemRelation(
      rel: _readString(json, ['rel', 'Rel']) ?? '',
      url: _readString(json, ['url', 'Url']) ?? '',
      title: _readNullableString(json, ['title', 'Title']),
    );
  }
}

class AzureDevOpsAttachmentSummary {
  final String id;
  final String fileName;
  final String url;
  final int? size;
  final String? comment;
  final int relationIndex;

  const AzureDevOpsAttachmentSummary({
    required this.id,
    required this.fileName,
    required this.url,
    this.size,
    this.comment,
    this.relationIndex = -1,
  });

  factory AzureDevOpsAttachmentSummary.fromJson(Map<String, dynamic> json) {
    return AzureDevOpsAttachmentSummary(
      id: _readString(json, ['id', 'Id']) ?? '',
      fileName:
          _readString(json, ['fileName', 'FileName', 'name', 'Name']) ?? '',
      url: _readString(json, ['url', 'Url']) ?? '',
      size: _readInt(json, ['size', 'Size', 'resourceSize', 'ResourceSize']),
      comment: _readNullableString(json, ['comment', 'Comment']),
      relationIndex: _readInt(json, ['relationIndex', 'RelationIndex']) ?? -1,
    );
  }

  static String? extractIdFromUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.pathSegments.isEmpty) return null;
    for (var i = uri.pathSegments.length - 1; i >= 0; i--) {
      final seg = uri.pathSegments[i].trim();
      if (seg.isNotEmpty) return Uri.decodeComponent(seg);
    }
    return null;
  }
}

class AzureDevOpsWorkItemStateOption {
  final String name;
  final String? color;
  final String? category;

  const AzureDevOpsWorkItemStateOption({
    required this.name,
    this.color,
    this.category,
  });

  factory AzureDevOpsWorkItemStateOption.fromJson(Map<String, dynamic> json) {
    return AzureDevOpsWorkItemStateOption(
      name: _readString(json, ['name', 'Name']) ?? '',
      color: _readNullableString(json, ['color', 'Color']),
      category: _readNullableString(json, ['category', 'Category']),
    );
  }
}

class AzureDevOpsWorkItemFieldDefinition {
  final String referenceName;
  final String name;
  final String? type;
  final bool alwaysRequired;
  final List<String> allowedValues;

  const AzureDevOpsWorkItemFieldDefinition({
    required this.referenceName,
    required this.name,
    this.type,
    this.alwaysRequired = false,
    this.allowedValues = const [],
  });

  bool get isHtmlOrLongText {
    final t = (type ?? '').toLowerCase();
    return t == 'html' || t == 'plaintext';
  }

  bool get isBoolean => (type ?? '').toLowerCase() == 'boolean';

  factory AzureDevOpsWorkItemFieldDefinition.fromJson(
    Map<String, dynamic> json,
  ) {
    return AzureDevOpsWorkItemFieldDefinition(
      referenceName:
          _readString(json, ['referenceName', 'ReferenceName']) ?? '',
      name: _readString(json, ['name', 'Name']) ?? '',
      type: _readNullableString(json, ['type', 'Type']),
      alwaysRequired: _readBool(json, ['alwaysRequired', 'AlwaysRequired']),
      allowedValues: _readStringList(json, ['allowedValues', 'AllowedValues']),
    );
  }
}

class AzureDevOpsWorkItemTypeMetadata {
  final String workItemType;
  final String project;
  final List<AzureDevOpsWorkItemStateOption> states;
  final List<AzureDevOpsWorkItemFieldDefinition> fields;

  const AzureDevOpsWorkItemTypeMetadata({
    required this.workItemType,
    required this.project,
    this.states = const [],
    this.fields = const [],
  });

  factory AzureDevOpsWorkItemTypeMetadata.fromJson(Map<String, dynamic> json) {
    final rawStates = _readList(json, ['states', 'States']) ?? const [];
    final rawFields = _readList(json, ['fields', 'Fields']) ?? const [];
    return AzureDevOpsWorkItemTypeMetadata(
      workItemType: _readString(json, ['workItemType', 'WorkItemType']) ?? '',
      project: _readString(json, ['project', 'Project']) ?? '',
      states: rawStates
          .whereType<Map>()
          .map(
            (e) => AzureDevOpsWorkItemStateOption.fromJson(
              Map<String, dynamic>.from(e),
            ),
          )
          .where((s) => s.name.trim().isNotEmpty)
          .toList(),
      fields: rawFields
          .whereType<Map>()
          .map(
            (e) => AzureDevOpsWorkItemFieldDefinition.fromJson(
              Map<String, dynamic>.from(e),
            ),
          )
          .where((f) => f.referenceName.trim().isNotEmpty)
          .toList(),
    );
  }

  /// Localiza un campo dinámicamente por coincidencia exacta de `referenceName`
  /// o por palabras clave en `referenceName` / `name` (normalizando tildes).
  AzureDevOpsWorkItemFieldDefinition? findField({
    List<String> exactReferenceNames = const [],
    List<String> keywords = const [],
    List<String> excludeKeywords = const [],
  }) {
    for (final ref in exactReferenceNames) {
      final refLower = ref.toLowerCase();
      for (final f in fields) {
        if (f.referenceName.toLowerCase() == refLower) return f;
      }
    }

    String norm(String raw) {
      return raw
          .toLowerCase()
          .replaceAll('á', 'a')
          .replaceAll('é', 'e')
          .replaceAll('í', 'i')
          .replaceAll('ó', 'o')
          .replaceAll('ú', 'u')
          .replaceAll('ñ', 'n');
    }

    final normExcludes = excludeKeywords.map(norm).toList();
    for (final kw in keywords) {
      final normKw = norm(kw);
      for (final f in fields) {
        final refN = norm(f.referenceName);
        final nameN = norm(f.name);
        if (normExcludes.any((ex) => refN.contains(ex) || nameN.contains(ex))) {
          continue;
        }
        if (refN.contains(normKw) || nameN.contains(normKw)) {
          return f;
        }
      }
    }
    return null;
  }

  AzureDevOpsWorkItemFieldDefinition? get priorityField =>
      findField(exactReferenceNames: const ['Microsoft.VSTS.Common.Priority']);

  /// Indica si la metadata recibida contiene definiciones de campos.
  /// Si está vacía (p. ej. backend anterior o respuesta parcial), se aplica
  /// fallback seguro manteniendo compatibilidad.
  bool get hasFieldMetadata => fields.isNotEmpty;

  /// Indica si el tipo de Work Item soporta el campo `Microsoft.VSTS.Common.Priority`.
  bool get supportsPriority => !hasFieldMetadata || priorityField != null;

  /// Valores enteros permitidos para `Priority` según la metadata del tipo.
  ///
  /// - Si no hay metadata de campos (`fields` vacío), retorna `[1, 2, 3, 4]`.
  /// - Si el tipo no define `Microsoft.VSTS.Common.Priority`, retorna `[]`.
  /// - Si el campo existe pero no restringe `allowedValues`, retorna `[1, 2, 3, 4]`.
  /// - Si define `allowedValues`, parsea los enteros válidos ordenados sin duplicados.
  List<int> get allowedPriorityValues {
    if (!hasFieldMetadata) return const [1, 2, 3, 4];
    final field = priorityField;
    if (field == null) return const [];
    if (field.allowedValues.isEmpty) return const [1, 2, 3, 4];
    final parsed = <int>{};
    for (final raw in field.allowedValues) {
      final value = int.tryParse(raw.trim());
      if (value != null) parsed.add(value);
    }
    final sorted = parsed.toList()..sort();
    return sorted;
  }

  AzureDevOpsWorkItemFieldDefinition? get acceptanceCriteriaField => findField(
    exactReferenceNames: const [
      'Microsoft.VSTS.Common.AcceptanceCriteria',
      'Custom.AcceptanceCriteria',
      'Custom.CriteriosAceptacion',
    ],
    keywords: const [
      'acceptancecriteria',
      'acceptance criteria',
      'criterio de aceptacion',
      'criterios de aceptacion',
      'aceptacion',
    ],
  );

  AzureDevOpsWorkItemFieldDefinition? get resolutionField => findField(
    exactReferenceNames: const [
      'Microsoft.VSTS.Common.Resolution',
      'Custom.Resolucion',
      'Custom.Resolution',
    ],
    keywords: const ['resolucion', 'resolution'],
    excludeKeywords: const ['date', 'fecha', 'by', 'por'],
  );

  AzureDevOpsWorkItemFieldDefinition? get certificationField => findField(
    exactReferenceNames: const [
      'Custom.Certificacion',
      'Custom.Certification',
      'Custom.CertificacionQA',
      'Custom.EstadoCertificacion',
    ],
    keywords: const ['certificacion', 'certification', 'certificado'],
    excludeKeywords: const ['date', 'fecha', 'by', 'por'],
  );

  /// Indica si este tipo de Work Item expone un campo de Certificación
  /// editable como texto/Markdown (caja de comentarios de certificación,
  /// excluyendo campos meramente booleanos).
  bool get hasCertificationCommentBox {
    final field = certificationField;
    return field != null && !field.isBoolean;
  }

  /// Indica si el tipo de Work Item declara explícitamente un campo por `referenceName`.
  bool hasField(String referenceName) {
    final lower = referenceName.trim().toLowerCase();
    if (lower.isEmpty) return false;
    return fields.any((f) => f.referenceName.toLowerCase() == lower);
  }

  AzureDevOpsWorkItemFieldDefinition? get descriptionField => findField(
    exactReferenceNames: const ['System.Description'],
    keywords: const ['system.description'],
  );

  AzureDevOpsWorkItemFieldDefinition? get systemInfoField => findField(
    exactReferenceNames: const [
      'Microsoft.VSTS.TCM.SystemInfo',
      'Custom.SystemInfo',
      'Custom.InformacionSistema',
    ],
    keywords: const [
      'systeminfo',
      'system info',
      'informacion del sistema',
      'informacion sistema',
    ],
  );

  AzureDevOpsWorkItemFieldDefinition? get reproStepsField => findField(
    exactReferenceNames: const [
      'Microsoft.VSTS.TCM.ReproSteps',
      'Custom.ReproSteps',
    ],
    keywords: const ['reprosteps', 'repro steps', 'pasos para reproducir'],
  );
}

class AzureDevOpsWorkItemDetail {
  final AzureDevOpsWorkItemSummary summary;
  final String? description;
  final Map<String, dynamic> extraFields;
  final List<AzureDevOpsWorkItemRelation> relations;
  final List<AzureDevOpsComment> comments;
  final List<AzureDevOpsAttachmentSummary> attachments;

  const AzureDevOpsWorkItemDetail({
    required this.summary,
    this.description,
    this.extraFields = const {},
    this.relations = const [],
    this.comments = const [],
    this.attachments = const [],
  });

  factory AzureDevOpsWorkItemDetail.fromJson(Map<String, dynamic> json) {
    final rawSummary = _readMap(json, ['summary', 'Summary']) ?? const {};
    final rawExtra = _readMap(json, ['extraFields', 'ExtraFields']) ?? const {};
    final rawRelations =
        _readList(json, ['relations', 'Relations']) ?? const [];
    final rawComments = _readList(json, ['comments', 'Comments']) ?? const [];
    final rawAttachments = _readList(json, ['attachments', 'Attachments']);

    final relations = rawRelations
        .whereType<Map>()
        .map(
          (e) => AzureDevOpsWorkItemRelation.fromJson(
            Map<String, dynamic>.from(e),
          ),
        )
        .toList();

    final List<AzureDevOpsAttachmentSummary> attachments;
    if (rawAttachments != null) {
      attachments = rawAttachments
          .whereType<Map>()
          .map(
            (e) => AzureDevOpsAttachmentSummary.fromJson(
              Map<String, dynamic>.from(e),
            ),
          )
          .toList();
    } else {
      // Fallback para respuestas antiguas del servidor que solo enviaban relations.
      attachments = [];
      for (var i = 0; i < rawRelations.length; i++) {
        final rawItem = rawRelations[i];
        if (rawItem is! Map) continue;
        final map = Map<String, dynamic>.from(rawItem);
        final rel = _readString(map, ['rel', 'Rel']) ?? '';
        if (rel.toLowerCase() != 'attachedfile') continue;

        final url = _readString(map, ['url', 'Url']) ?? '';
        final attrs = _readMap(map, ['attributes', 'Attributes']);
        final id = AzureDevOpsAttachmentSummary.extractIdFromUrl(url) ?? '';
        final attrName = attrs != null
            ? _readNullableString(attrs, ['name', 'Name'])
            : null;
        final title = _readNullableString(map, ['title', 'Title']);
        final fileName = (attrName != null && attrName.trim().isNotEmpty)
            ? attrName.trim()
            : (title != null && title.trim().isNotEmpty)
            ? title.trim()
            : (id.isNotEmpty ? id : 'adjunto-${i + 1}');
        final size = attrs != null
            ? _readInt(attrs, ['resourceSize', 'ResourceSize', 'size', 'Size'])
            : null;
        final comment = attrs != null
            ? _readNullableString(attrs, ['comment', 'Comment'])
            : null;

        attachments.add(
          AzureDevOpsAttachmentSummary(
            id: id,
            fileName: fileName,
            url: url,
            size: size,
            comment: comment,
            relationIndex: i,
          ),
        );
      }
    }

    return AzureDevOpsWorkItemDetail(
      summary: AzureDevOpsWorkItemSummary.fromJson(rawSummary),
      description: _readNullableString(json, ['description', 'Description']),
      extraFields: Map<String, dynamic>.from(rawExtra),
      relations: relations,
      comments: rawComments
          .whereType<Map>()
          .map((e) => AzureDevOpsComment.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      attachments: attachments,
    );
  }

  /// Obtiene el valor de un campo en `extraFields` haciendo matching case-insensitive.
  dynamic readExtraField(String referenceName) {
    if (extraFields.containsKey(referenceName)) {
      return extraFields[referenceName];
    }
    final target = referenceName.toLowerCase();
    for (final entry in extraFields.entries) {
      if (entry.key.toLowerCase() == target) {
        return entry.value;
      }
    }
    return null;
  }

  AzureDevOpsWorkItemDetail copyWith({
    AzureDevOpsWorkItemSummary? summary,
    String? description,
    Map<String, dynamic>? extraFields,
    List<AzureDevOpsWorkItemRelation>? relations,
    List<AzureDevOpsComment>? comments,
    List<AzureDevOpsAttachmentSummary>? attachments,
  }) {
    return AzureDevOpsWorkItemDetail(
      summary: summary ?? this.summary,
      description: description ?? this.description,
      extraFields: extraFields ?? this.extraFields,
      relations: relations ?? this.relations,
      comments: comments ?? this.comments,
      attachments: attachments ?? this.attachments,
    );
  }
}

class TicketPaseConsolidado {
  final String ticketDespliegueId;
  final int version;
  final String tipoSolicitud;
  final String numeroSolicitud;
  final String autoriza;
  final String usuarioCrea;
  final String? usuarioActualiza;
  final String database;
  final String databaseDestino;
  final String? hrEjecucion;
  final String? url;
  final int? workItemId;
  final AzureDevOpsWorkItemSummary? workItem;
  final String estadoVinculo;
  final String? advertencia;

  const TicketPaseConsolidado({
    required this.ticketDespliegueId,
    required this.version,
    required this.tipoSolicitud,
    required this.numeroSolicitud,
    required this.autoriza,
    required this.usuarioCrea,
    this.usuarioActualiza,
    required this.database,
    required this.databaseDestino,
    this.hrEjecucion,
    this.url,
    this.workItemId,
    this.workItem,
    required this.estadoVinculo,
    this.advertencia,
  });

  bool get isVinculado => estadoVinculo.toLowerCase() == 'vinculado';
  bool get isSinWorkItemId => estadoVinculo.toLowerCase() == 'sinworkitemid';
  bool get isNoEncontrado =>
      estadoVinculo.toLowerCase() == 'noencontradoendevops';

  factory TicketPaseConsolidado.fromJson(Map<String, dynamic> json) {
    final rawWorkItem = _readMap(json, ['workItem', 'WorkItem']);
    return TicketPaseConsolidado(
      ticketDespliegueId:
          _readString(json, ['ticketDespliegueId', 'TicketDespliegueId']) ?? '',
      version: _readInt(json, ['version', 'Version']) ?? 1,
      tipoSolicitud:
          _readString(json, ['tipoSolicitud', 'TipoSolicitud']) ?? '',
      numeroSolicitud:
          _readString(json, ['numeroSolicitud', 'NumeroSolicitud']) ?? '',
      autoriza: _readString(json, ['autoriza', 'Autoriza']) ?? '',
      usuarioCrea: _readString(json, ['usuarioCrea', 'UsuarioCrea']) ?? '',
      usuarioActualiza: _readNullableString(json, [
        'usuarioActualiza',
        'UsuarioActualiza',
      ]),
      database: _readString(json, ['database', 'Database']) ?? '',
      databaseDestino:
          _readString(json, ['databaseDestino', 'DatabaseDestino']) ?? '',
      hrEjecucion: _readNullableString(json, ['hrEjecucion', 'HrEjecucion']),
      url: _readNullableString(json, ['url', 'Url']),
      workItemId: _readInt(json, ['workItemId', 'WorkItemId']),
      workItem: rawWorkItem != null
          ? AzureDevOpsWorkItemSummary.fromJson(rawWorkItem)
          : null,
      estadoVinculo:
          _readString(json, ['estadoVinculo', 'EstadoVinculo']) ??
          'SinWorkItemId',
      advertencia: _readNullableString(json, ['advertencia', 'Advertencia']),
    );
  }
}

class PasesConsolidadosResult {
  final List<TicketPaseConsolidado> items;
  final int pagina;
  final int top;
  final bool tieneSiguiente;
  final bool tienePrevio;
  final int totalVinculadosDevOps;
  final int totalSinWorkItemId;

  const PasesConsolidadosResult({
    required this.items,
    required this.pagina,
    required this.top,
    required this.tieneSiguiente,
    required this.tienePrevio,
    required this.totalVinculadosDevOps,
    required this.totalSinWorkItemId,
  });

  factory PasesConsolidadosResult.fromJson(
    Map<String, dynamic> json, {
    int fallbackPage = 1,
    int fallbackTop = 50,
  }) {
    final rawItems = _readList(json, ['items', 'Items']) ?? const [];
    return PasesConsolidadosResult(
      items: rawItems
          .whereType<Map>()
          .map(
            (e) => TicketPaseConsolidado.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
      pagina: _readInt(json, ['pagina', 'Pagina']) ?? fallbackPage,
      top: _readInt(json, ['top', 'Top']) ?? fallbackTop,
      tieneSiguiente: _readBool(json, ['tieneSiguiente', 'TieneSiguiente']),
      tienePrevio: _readBool(json, ['tienePrevio', 'TienePrevio']),
      totalVinculadosDevOps:
          _readInt(json, ['totalVinculadosDevOps', 'TotalVinculadosDevOps']) ??
          0,
      totalSinWorkItemId:
          _readInt(json, ['totalSinWorkItemId', 'TotalSinWorkItemId']) ?? 0,
    );
  }
}

class AzureDevOpsBuildSummary {
  final int id;
  final String buildNumber;
  final String? definitionName;
  final String status;
  final String? result;
  final String? sourceBranch;
  final String? requestedFor;
  final String? requestedForEmail;
  final String? queueTime;
  final String? startTime;
  final String? finishTime;
  final String? webUrl;

  const AzureDevOpsBuildSummary({
    required this.id,
    required this.buildNumber,
    this.definitionName,
    required this.status,
    this.result,
    this.sourceBranch,
    this.requestedFor,
    this.requestedForEmail,
    this.queueTime,
    this.startTime,
    this.finishTime,
    this.webUrl,
  });

  factory AzureDevOpsBuildSummary.fromJson(Map<String, dynamic> json) {
    return AzureDevOpsBuildSummary(
      id: _readInt(json, ['id', 'Id']) ?? 0,
      buildNumber: _readString(json, ['buildNumber', 'BuildNumber']) ?? '',
      definitionName: _readNullableString(json, [
        'definitionName',
        'DefinitionName',
      ]),
      status: _readString(json, ['status', 'Status']) ?? '',
      result: _readNullableString(json, ['result', 'Result']),
      sourceBranch: _readNullableString(json, ['sourceBranch', 'SourceBranch']),
      requestedFor: _readNullableString(json, ['requestedFor', 'RequestedFor']),
      requestedForEmail: _readNullableString(json, [
        'requestedForEmail',
        'RequestedForEmail',
      ]),
      queueTime: _readNullableString(json, ['queueTime', 'QueueTime']),
      startTime: _readNullableString(json, ['startTime', 'StartTime']),
      finishTime: _readNullableString(json, ['finishTime', 'FinishTime']),
      webUrl: _readNullableString(json, ['webUrl', 'WebUrl']),
    );
  }
}

class AzureDevOpsReleaseEnvironment {
  final int id;
  final String name;
  final String status;

  const AzureDevOpsReleaseEnvironment({
    required this.id,
    required this.name,
    required this.status,
  });

  factory AzureDevOpsReleaseEnvironment.fromJson(Map<String, dynamic> json) {
    return AzureDevOpsReleaseEnvironment(
      id: _readInt(json, ['id', 'Id']) ?? 0,
      name: _readString(json, ['name', 'Name']) ?? '',
      status: _readString(json, ['status', 'Status']) ?? '',
    );
  }
}

class AzureDevOpsReleaseSummary {
  final int id;
  final String name;
  final String? definitionName;
  final String status;
  final String? createdBy;
  final String? createdOn;
  final String? webUrl;
  final List<AzureDevOpsReleaseEnvironment> environments;

  const AzureDevOpsReleaseSummary({
    required this.id,
    required this.name,
    this.definitionName,
    required this.status,
    this.createdBy,
    this.createdOn,
    this.webUrl,
    this.environments = const [],
  });

  factory AzureDevOpsReleaseSummary.fromJson(Map<String, dynamic> json) {
    final rawEnvs =
        _readList(json, ['environments', 'Environments']) ?? const [];
    return AzureDevOpsReleaseSummary(
      id: _readInt(json, ['id', 'Id']) ?? 0,
      name: _readString(json, ['name', 'Name']) ?? '',
      definitionName: _readNullableString(json, [
        'definitionName',
        'DefinitionName',
      ]),
      status: _readString(json, ['status', 'Status']) ?? '',
      createdBy: _readNullableString(json, ['createdBy', 'CreatedBy']),
      createdOn: _readNullableString(json, ['createdOn', 'CreatedOn']),
      webUrl: _readNullableString(json, ['webUrl', 'WebUrl']),
      environments: rawEnvs
          .whereType<Map>()
          .map(
            (e) => AzureDevOpsReleaseEnvironment.fromJson(
              Map<String, dynamic>.from(e),
            ),
          )
          .toList(),
    );
  }
}

class AzureDevOpsPipelinesPaseResult {
  final int? workItemId;
  final String? branch;
  final List<AzureDevOpsBuildSummary> builds;
  final List<AzureDevOpsReleaseSummary> releases;

  const AzureDevOpsPipelinesPaseResult({
    this.workItemId,
    this.branch,
    this.builds = const [],
    this.releases = const [],
  });

  factory AzureDevOpsPipelinesPaseResult.fromJson(Map<String, dynamic> json) {
    final rawBuilds = _readList(json, ['builds', 'Builds']) ?? const [];
    final rawReleases = _readList(json, ['releases', 'Releases']) ?? const [];
    return AzureDevOpsPipelinesPaseResult(
      workItemId: _readInt(json, ['workItemId', 'WorkItemId']),
      branch: _readNullableString(json, ['branch', 'Branch']),
      builds: rawBuilds
          .whereType<Map>()
          .map(
            (e) =>
                AzureDevOpsBuildSummary.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
      releases: rawReleases
          .whereType<Map>()
          .map(
            (e) => AzureDevOpsReleaseSummary.fromJson(
              Map<String, dynamic>.from(e),
            ),
          )
          .toList(),
    );
  }
}

/// Opción de tipo de Work Item devuelta por `GET /tools/azure-devops/workitem-types`.
class AzureDevOpsWorkItemTypeOption {
  final String name;
  final String? referenceName;
  final String? description;
  final String? color;
  final String? iconUrl;
  final bool isDisabled;
  final String? project;
  final List<AzureDevOpsWorkItemStateOption> states;

  const AzureDevOpsWorkItemTypeOption({
    required this.name,
    this.referenceName,
    this.description,
    this.color,
    this.iconUrl,
    this.isDisabled = false,
    this.project,
    this.states = const [],
  });

  factory AzureDevOpsWorkItemTypeOption.fromJson(Map<String, dynamic> json) {
    final rawStates = _readList(json, ['states', 'States']) ?? const [];
    final parsedStates = <AzureDevOpsWorkItemStateOption>[];
    final seenStates = <String>{};
    for (final item in rawStates) {
      AzureDevOpsWorkItemStateOption? st;
      if (item is Map) {
        st = AzureDevOpsWorkItemStateOption.fromJson(
          Map<String, dynamic>.from(item),
        );
      } else if (item is String && item.trim().isNotEmpty) {
        st = AzureDevOpsWorkItemStateOption(name: item.trim());
      }
      if (st != null &&
          st.name.trim().isNotEmpty &&
          seenStates.add(st.name.trim().toLowerCase())) {
        parsedStates.add(st);
      }
    }

    return AzureDevOpsWorkItemTypeOption(
      name:
          _readString(json, ['name', 'Name', 'workItemType', 'WorkItemType']) ??
          '',
      referenceName: _readNullableString(json, [
        'referenceName',
        'ReferenceName',
      ]),
      description: _readNullableString(json, ['description', 'Description']),
      color: _readNullableString(json, ['color', 'Color']),
      iconUrl: _readNullableString(json, ['iconUrl', 'IconUrl']),
      isDisabled: _readBool(json, ['isDisabled', 'IsDisabled']),
      project: _readNullableString(json, ['project', 'Project']),
      states: parsedStates,
    );
  }
}

/// Proyecto de Azure DevOps devuelto por `GET /tools/azure-devops/projects`.
class AzureDevOpsProjectOption {
  final String id;
  final String name;
  final String? description;
  final String? state;
  final String? visibility;
  final String? url;
  final String? lastUpdateTime;

  const AzureDevOpsProjectOption({
    this.id = '',
    required this.name,
    this.description,
    this.state,
    this.visibility,
    this.url,
    this.lastUpdateTime,
  });

  factory AzureDevOpsProjectOption.fromJson(Map<String, dynamic> json) {
    return AzureDevOpsProjectOption(
      id: _readString(json, ['id', 'Id']) ?? '',
      name: _readString(json, ['name', 'Name', 'project', 'Project']) ?? '',
      description: _readNullableString(json, ['description', 'Description']),
      state: _readNullableString(json, ['state', 'State']),
      visibility: _readNullableString(json, ['visibility', 'Visibility']),
      url: _readNullableString(json, ['url', 'Url']),
      lastUpdateTime: _readNullableString(json, [
        'lastUpdateTime',
        'LastUpdateTime',
      ]),
    );
  }
}

/// Identidad / usuario de Azure DevOps devuelto por
/// `GET /tools/azure-devops/identities` o inferido localmente desde los
/// participantes de un Work Item.
class AzureDevOpsIdentity {
  /// GUID de identidad en Azure DevOps (LocalId / IdentityId). Puede estar
  /// vacío cuando la sugerencia se infiere localmente sin consultar el
  /// endpoint de identidades.
  final String id;
  final String displayName;
  final String? uniqueName;
  final String? descriptor;
  final String? imageUrl;

  const AzureDevOpsIdentity({
    this.id = '',
    required this.displayName,
    this.uniqueName,
    this.descriptor,
    this.imageUrl,
  });

  bool get hasIdentityId => id.trim().isNotEmpty;

  /// Etiqueta visible al insertar la mención en el editor (`@Nombre`).
  String get mentionLabel => '@${displayName.trim()}';

  /// Etiqueta HTML nativa de mención de Azure DevOps (`data-vss-mention`) si
  /// existe [id]; en caso contrario devuelve `@Nombre`.
  String toDevOpsMentionHtml() {
    final cleanLabel = displayName.trim();
    if (cleanLabel.isEmpty) return '';
    final cleanId = id.trim();
    if (cleanId.isEmpty) return '@$cleanLabel';
    final escapedLabel = cleanLabel
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
    return '<a href="#" data-vss-mention="version:2.0,$cleanId">@$escapedLabel</a>';
  }

  /// Clave estable para deduplicar sugerencias (prioriza `id`, luego
  /// `uniqueName` y finalmente `displayName`).
  String get dedupeKey {
    final cleanId = id.trim().toLowerCase();
    if (cleanId.isNotEmpty) return 'id:$cleanId';
    final cleanEmail = (uniqueName ?? '').trim().toLowerCase();
    if (cleanEmail.isNotEmpty) return 'mail:$cleanEmail';
    return 'name:${displayName.trim().toLowerCase()}';
  }

  /// Indica si la identidad coincide con el texto buscado tras `@`.
  bool matchesQuery(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (displayName.toLowerCase().contains(q)) return true;
    final mail = (uniqueName ?? '').toLowerCase();
    if (mail.contains(q)) return true;
    return false;
  }

  factory AzureDevOpsIdentity.fromJson(Map<String, dynamic> json) {
    final rawDisplay =
        _readString(json, [
          'displayName',
          'DisplayName',
          'name',
          'Name',
          'providerDisplayName',
          'ProviderDisplayName',
        ]) ??
        '';
    final rawUnique = _readNullableString(json, [
      'uniqueName',
      'UniqueName',
      'email',
      'Email',
      'mail',
      'Mail',
      'signInAddress',
      'SignInAddress',
    ]);
    final resolvedDisplay = rawDisplay.trim().isNotEmpty
        ? rawDisplay.trim()
        : (rawUnique?.trim() ?? '');
    return AzureDevOpsIdentity(
      id:
          _readString(json, [
            'id',
            'Id',
            'localId',
            'LocalId',
            'identityId',
            'IdentityId',
          ]) ??
          '',
      displayName: resolvedDisplay,
      uniqueName: rawUnique,
      descriptor: _readNullableString(json, [
        'descriptor',
        'Descriptor',
        'subjectDescriptor',
        'SubjectDescriptor',
      ]),
      imageUrl: _readNullableString(json, ['imageUrl', 'ImageUrl']),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'displayName': displayName,
    if (uniqueName != null && uniqueName!.isNotEmpty) 'uniqueName': uniqueName,
    if (descriptor != null && descriptor!.isNotEmpty) 'descriptor': descriptor,
    if (imageUrl != null && imageUrl!.isNotEmpty) 'imageUrl': imageUrl,
  };
}

/// Solicitud para crear un nuevo Work Item en Azure DevOps vía
/// `POST /tools/azure-devops/workitems`.
class AzureDevOpsCreateWorkItemRequest {
  final String workItemType;
  final String title;
  final String? project;
  final String? description;
  final String? asignadoA;
  final String? estadoInicial;
  final int? prioridad;
  final List<String> tags;
  final String? iterationPath;
  final String? areaPath;
  final int? parentWorkItemId;
  final Map<String, dynamic>? camposAdicionalesJson;
  final String? comentario;
  final String? usuarioEjecuta;
  final bool notificarInvolucrados;

  const AzureDevOpsCreateWorkItemRequest({
    required this.workItemType,
    required this.title,
    this.project,
    this.description,
    this.asignadoA,
    this.estadoInicial,
    this.prioridad,
    this.tags = const [],
    this.iterationPath,
    this.areaPath,
    this.parentWorkItemId,
    this.camposAdicionalesJson,
    this.comentario,
    this.usuarioEjecuta,
    this.notificarInvolucrados = true,
  });

  /// Serializa el payload JSON omitiendo campos opcionales nulos o vacíos,
  /// siguiendo el contrato MCPSirweb (`titulo`, `descripcion`, `project`,
  /// `comentario`).
  Map<String, dynamic> toJson({required String resolvedUsuarioEjecuta}) {
    final body = <String, dynamic>{
      'workItemType': workItemType.trim(),
      'titulo': title.trim(),
      'usuarioEjecuta': resolvedUsuarioEjecuta,
      'notificarInvolucrados': notificarInvolucrados,
    };

    final proj = project?.trim();
    if (proj != null && proj.isNotEmpty) {
      body['project'] = proj;
    }
    final desc = description?.trim();
    if (desc != null && desc.isNotEmpty) {
      body['descripcion'] = desc;
    }
    final assignee = asignadoA?.trim();
    if (assignee != null && assignee.isNotEmpty) {
      body['asignadoA'] = assignee;
    }
    final state = estadoInicial?.trim();
    if (state != null && state.isNotEmpty) {
      body['estadoInicial'] = state;
    }
    if (prioridad != null) {
      body['prioridad'] = prioridad;
    }
    final cleanedTags = tags
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (cleanedTags.isNotEmpty) {
      body['tags'] = cleanedTags.join(', ');
    }
    final iter = iterationPath?.trim();
    if (iter != null && iter.isNotEmpty) {
      body['iterationPath'] = iter;
    }
    final area = areaPath?.trim();
    if (area != null && area.isNotEmpty) {
      body['areaPath'] = area;
    }
    if (parentWorkItemId != null && parentWorkItemId! > 0) {
      body['parentWorkItemId'] = parentWorkItemId;
    }
    if (camposAdicionalesJson != null && camposAdicionalesJson!.isNotEmpty) {
      body['camposAdicionalesJson'] = camposAdicionalesJson;
    }
    final note = comentario?.trim();
    if (note != null && note.isNotEmpty) {
      body['comentario'] = note;
    }
    return body;
  }
}

/// Resultado devuelto por el asistente guiado de creación de Work Items.
class AzureDevOpsCreateWorkItemResult {
  final AzureDevOpsWorkItemSummary workItem;
  final bool createLocalTicket;

  const AzureDevOpsCreateWorkItemResult({
    required this.workItem,
    this.createLocalTicket = false,
  });
}

/// Excepción tipada para errores devueltos por `/tools/azure-devops/*`.
class AzureDevOpsApiException implements Exception {
  final String message;
  final bool isAuthError;
  final bool isRevisionConflict;
  final bool isNotFound;
  final int? statusCode;

  const AzureDevOpsApiException(
    this.message, {
    this.isAuthError = false,
    this.isRevisionConflict = false,
    this.isNotFound = false,
    this.statusCode,
  });

  @override
  String toString() => message;

  static bool looksLikeNotFound(String text, {int? statusCode}) {
    if (statusCode == 404) return true;
    final lower = text.toLowerCase();
    return lower.contains('http 404') ||
        RegExp(r'\b404\b').hasMatch(lower) ||
        lower.contains('tf401232') ||
        lower.contains('does not exist') ||
        lower.contains('no existe') ||
        lower.contains('no encontrado') ||
        lower.contains('not found') ||
        lower.contains('was deleted') ||
        lower.contains('has been deleted') ||
        lower.contains('fue eliminado');
  }

  static bool looksLikeAuthError(String text) {
    final lower = text.toLowerCase();
    // Un 404 / TF401232 de Azure DevOps indica que el Work Item no existe
    // (por ejemplo, un número de solicitud local que no es un Work Item ID),
    // no que la credencial/PAT sea inválida.
    if (looksLikeNotFound(text)) {
      return false;
    }
    return RegExp(r'\b(401|403)\b').hasMatch(lower) ||
        lower.contains('unauthorized') ||
        lower.contains('forbidden') ||
        lower.contains('credencial') ||
        lower.contains('expirad') ||
        lower.contains('expired') ||
        lower.contains('x-azdo-pat') ||
        lower.contains('x-azdo-bearer') ||
        lower.contains('autentic') ||
        lower.contains('token inválido') ||
        lower.contains('token invalido') ||
        lower.contains('pat inválido') ||
        lower.contains('pat invalido') ||
        lower.contains('no se proporcionó credencial') ||
        lower.contains('no se proporciono credencial') ||
        lower.contains('missing credentials');
  }

  static bool looksLikeRevisionConflict(String text) {
    final lower = text.toLowerCase();
    return lower.contains('expectedrev') ||
        lower.contains('revisión') ||
        lower.contains('revision') ||
        lower.contains('concurren') ||
        lower.contains('conflict') ||
        lower.contains('412') ||
        lower.contains('modificado por otro');
  }
}

/// Extrae el Work Item ID **exclusivamente** desde el número final del campo
/// `url` de un `TicketDespliegue` (ej.
/// `https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/347025` → `347025`
/// o `https://dev.azure.com/humanoseguros/App_Intermediarios/_workitems/edit/347025`).
///
/// Nunca utiliza `numeroSolicitud` porque ese campo corresponde a sistemas
/// externos (Matriz / FreshServer / Satélite, ej. `1366`, `SR-59716`, `CHN-2884`).
int? extractAzureDevOpsWorkItemId({String? url}) {
  if (url == null || url.trim().isEmpty) return null;
  final clean = url.trim();

  // Quitar query string y fragmento antes de evaluar el segmento numérico final
  final withoutQuery = clean.split('?').first.split('#').first;
  final trimmed = withoutQuery.endsWith('/')
      ? withoutQuery.substring(0, withoutQuery.length - 1)
      : withoutQuery;

  // Coincide con .../347025 al final de la URL (cualquier proyecto de Azure DevOps)
  final trailingMatch = RegExp(r'/(\d+)$').firstMatch(trimmed);
  if (trailingMatch != null) {
    final parsed = int.tryParse(trailingMatch.group(1)!);
    if (parsed != null && parsed > 0) return parsed;
  }
  return null;
}

/// Resultado de parsear una entrada libre de Work Item IDs y/o URLs de Azure DevOps.
class ParsedAzureDevOpsWorkItemIds {
  final List<int> ids;
  final List<String> invalidTokens;

  const ParsedAzureDevOpsWorkItemIds({
    required this.ids,
    required this.invalidTokens,
  });

  bool get hasValidIds => ids.isNotEmpty;
  bool get hasInvalidTokens => invalidTokens.isNotEmpty;
}

/// Parsea una cadena con uno o varios Work Item IDs (ej. `339737`, `#339737`,
/// `WI-339737`, `339737, 339740`) y/o URLs de Azure DevOps
/// (`https://dev.azure.com/.../_workitems/edit/347025` o `?workitem=347025`).
///
/// Preserva el orden de ingreso, deduplica IDs y reporta cualquier token no
/// interpretable en [ParsedAzureDevOpsWorkItemIds.invalidTokens].
ParsedAzureDevOpsWorkItemIds parseAzureDevOpsWorkItemIds(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return const ParsedAzureDevOpsWorkItemIds(ids: [], invalidTokens: []);
  }
  final tokens = raw
      .trim()
      .split(RegExp(r'[,;\s]+'))
      .map((t) => t.trim())
      .where((t) => t.isNotEmpty);

  final ids = <int>[];
  final seen = <int>{};
  final invalid = <String>[];

  for (final token in tokens) {
    final fromUrl = extractAzureDevOpsWorkItemId(url: token);
    if (fromUrl != null) {
      if (seen.add(fromUrl)) ids.add(fromUrl);
      continue;
    }

    if (token.contains('://')) {
      final parsedUri = Uri.tryParse(token);
      if (parsedUri != null) {
        String? queryWi;
        for (final entry in parsedUri.queryParameters.entries) {
          if (entry.key.toLowerCase() == 'workitem') {
            queryWi = entry.value.trim();
            break;
          }
        }
        final fromQuery = queryWi != null ? int.tryParse(queryWi) : null;
        if (fromQuery != null && fromQuery > 0) {
          if (seen.add(fromQuery)) ids.add(fromQuery);
          continue;
        }
      }
    }

    final cleaned = token.replaceFirst(
      RegExp(r'^(?:wi[-#:]?|#)', caseSensitive: false),
      '',
    );
    if (RegExp(r'^\d+$').hasMatch(cleaned)) {
      final parsed = int.tryParse(cleaned);
      if (parsed != null && parsed > 0) {
        if (seen.add(parsed)) ids.add(parsed);
        continue;
      }
    }

    invalid.add(token);
  }

  return ParsedAzureDevOpsWorkItemIds(
    ids: List.unmodifiable(ids),
    invalidTokens: List.unmodifiable(invalid),
  );
}

/// Resuelve el nombre del proyecto de Azure DevOps a partir de:
/// 1. [project] explícito (ej. `wi.project`),
/// 2. el primer segmento de [areaPath] antes de `\` o `/` (ej. `SirWeb\Backend` → `SirWeb`),
/// 3. la URL del Work Item en Azure DevOps (ej. `https://dev.azure.com/org/Proyecto/_workitems/edit/123` → `Proyecto`).
///
/// Retorna `null` si no se puede determinar.
String? resolveAzureDevOpsProjectName({
  String? project,
  String? areaPath,
  String? url,
}) {
  final cleanProject = project?.trim() ?? '';
  if (cleanProject.isNotEmpty) return cleanProject;

  final cleanArea = areaPath?.trim() ?? '';
  if (cleanArea.isNotEmpty) {
    final firstSegment = cleanArea.split(RegExp(r'[\\/]+')).first.trim();
    if (firstSegment.isNotEmpty) return firstSegment;
  }

  final cleanUrl = url?.trim() ?? '';
  if (cleanUrl.isNotEmpty) {
    final uri = Uri.tryParse(cleanUrl);
    if (uri != null && uri.pathSegments.isNotEmpty) {
      final host = uri.host.toLowerCase();
      final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      final workItemsIdx = segments.indexWhere(
        (s) => s.toLowerCase() == '_workitems',
      );
      if (workItemsIdx > 0) {
        final rawProject = segments[workItemsIdx - 1];
        final decoded = Uri.decodeComponent(rawProject).trim();
        if (decoded.isNotEmpty && !decoded.startsWith('_')) {
          return decoded;
        }
      } else if (host == 'dev.azure.com' && segments.length >= 2) {
        final decoded = Uri.decodeComponent(segments[1]).trim();
        if (decoded.isNotEmpty && !decoded.startsWith('_')) {
          return decoded;
        }
      } else if (host.endsWith('.visualstudio.com') && segments.isNotEmpty) {
        final decoded = Uri.decodeComponent(segments[0]).trim();
        if (decoded.isNotEmpty && !decoded.startsWith('_')) {
          return decoded;
        }
      }
    }
  }

  return null;
}

/// Construye la URL estándar de un Work Item en `humanoseguros/<project>`.
String buildAzureDevOpsWorkItemUrl(
  int workItemId, {
  String project = 'SirWeb',
}) =>
    'https://dev.azure.com/humanoseguros/$project/_workitems/edit/$workItemId';

// ── Helpers de deserialización ───────────────────────────────────────────────

String? _readString(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    final v = json[key];
    if (v != null) return v.toString();
  }
  return null;
}

String? _readNullableString(Map<String, dynamic> json, List<String> keys) {
  final val = _readString(json, keys);
  if (val == null || val.trim().isEmpty) return null;
  return val;
}

int? _readInt(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    final v = json[key];
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) {
      final parsed = int.tryParse(v.trim());
      if (parsed != null) return parsed;
    }
  }
  return null;
}

bool _readBool(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    final v = json[key];
    if (v is bool) return v;
    if (v is String) {
      final s = v.trim().toLowerCase();
      if (s == 'true' || s == '1') return true;
      if (s == 'false' || s == '0') return false;
    }
    if (v is num) return v != 0;
  }
  return false;
}

List<String> _readStringList(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    final v = json[key];
    if (v is List) {
      return v
          .map((e) => e?.toString().trim() ?? '')
          .where((e) => e.isNotEmpty)
          .toList();
    }
    if (v is String && v.trim().isNotEmpty) {
      return v
          .split(RegExp(r'[;,]'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }
  }
  return const [];
}

Map<String, dynamic>? _readMap(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    final v = json[key];
    if (v is Map<String, dynamic>) return v;
    if (v is Map) return Map<String, dynamic>.from(v);
  }
  return null;
}

List<dynamic>? _readList(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    final v = json[key];
    if (v is List) return v;
  }
  return null;
}
