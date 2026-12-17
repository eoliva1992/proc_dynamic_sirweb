import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, KeyDownEvent, LogicalKeyboardKey;
import '../app_toast.dart';

/// Editor de lista de artefactos con Chips interactivos, soporte para:
/// - Agregar elementos presionando Enter o botón "+"
/// - Pegar texto separado por comas (división automática y eliminación de duplicados)
/// - Copiar nombre individual o todos los nombres de la sección
/// - Editar el nombre de un ítem in-place con doble clic (Enter confirma, Esc cancela)
/// - Eliminar ítems individuales con botón (x)
/// - Botón para limpiar todos los elementos
/// - Contador visual con badge temático
class ArtifactListEditor extends StatefulWidget {
  final String title;
  final String hintText;
  final IconData icon;
  final Color color;
  final List<String> items;
  final ValueChanged<List<String>> onChanged;

  /// Callback opcional invocado cuando el usuario renombra un elemento con doble clic.
  /// Si se proporciona, se invoca en lugar de [onChanged] para permitir preservar metadatos
  /// asociados (por ejemplo, el contenido de un script SQL/BLK/RSQL o el orden de ejecución).
  final void Function(String oldName, String newName)? onItemRenamed;
  final String? emptyMessage;
  final ValueChanged<String>? onItemTap;
  final Widget? trailingHeaderAction;
  final bool? initiallyExpanded;
  final bool collapsible;

  /// Prefijo visual opcional para cada elemento en la lista (ej. '[SQL]', '[BLK]').
  final String? itemPrefix;

  const ArtifactListEditor({
    super.key,
    required this.title,
    required this.hintText,
    required this.icon,
    required this.color,
    required this.items,
    required this.onChanged,
    this.onItemRenamed,
    this.emptyMessage,
    this.onItemTap,
    this.trailingHeaderAction,
    this.initiallyExpanded,
    this.collapsible = true,
    this.itemPrefix,
  });

  @override
  State<ArtifactListEditor> createState() => _ArtifactListEditorState();
}

class _ArtifactListEditorState extends State<ArtifactListEditor> {
  final TextEditingController _inputCtrl = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final TextEditingController _editCtrl = TextEditingController();
  final FocusNode _editFocusNode = FocusNode();
  int? _editingIndex;
  late bool _isExpanded;

  @override
  void initState() {
    super.initState();
    _isExpanded = widget.collapsible
        ? (widget.initiallyExpanded ?? widget.items.isNotEmpty)
        : true;
    _editFocusNode.addListener(_handleEditFocusChange);
  }

  @override
  void dispose() {
    _editFocusNode.removeListener(_handleEditFocusChange);
    _inputCtrl.dispose();
    _focusNode.dispose();
    _editCtrl.dispose();
    _editFocusNode.dispose();
    super.dispose();
  }

  void _handleEditFocusChange() {
    if (!_editFocusNode.hasFocus && _editingIndex != null) {
      _commitEdit();
    }
  }

  void _startEditing(int index) {
    if (index < 0 || index >= widget.items.length) return;
    setState(() {
      _editingIndex = index;
      _editCtrl.text = widget.items[index];
      _editCtrl.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _editCtrl.text.length,
      );
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editingIndex == index) {
        _editFocusNode.requestFocus();
      }
    });
  }

  void _cancelEdit() {
    if (_editingIndex == null) return;
    setState(() {
      _editingIndex = null;
    });
  }

  void _commitEdit() {
    final index = _editingIndex;
    if (index == null) return;
    if (index < 0 || index >= widget.items.length) {
      setState(() => _editingIndex = null);
      return;
    }

    final oldName = widget.items[index];
    final newName = _editCtrl.text.trim();
    setState(() => _editingIndex = null);

    if (newName.isEmpty || newName == oldName) return;

    // Evitar duplicados con otro elemento existente
    final duplicateIdx = widget.items.indexOf(newName);
    if (duplicateIdx >= 0 && duplicateIdx != index) {
      AppToast.warning('Ya existe un elemento llamado "$newName"');
      return;
    }

    if (widget.onItemRenamed != null) {
      widget.onItemRenamed!(oldName, newName);
    } else {
      final updated = List<String>.from(widget.items);
      updated[index] = newName;
      widget.onChanged(updated);
    }
  }

  Future<void> _copyItemName(String item) async {
    await Clipboard.setData(ClipboardData(text: item));
    AppToast.info('Copiado: $item');
  }

  Future<void> _copyAllItems() async {
    if (widget.items.isEmpty) return;
    final text = widget.items.join(', ');
    await Clipboard.setData(ClipboardData(text: text));
    AppToast.info(
      '${widget.items.length} elemento${widget.items.length == 1 ? '' : 's'} copiado${widget.items.length == 1 ? '' : 's'} al portapapeles',
    );
  }

  void _addItemFromInput() {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) return;

    final updated = List<String>.from(widget.items);
    // Soporte para texto con comas pegado o tipeado
    final parts = text.split(',');
    for (final raw in parts) {
      final clean = raw.trim();
      if (clean.isNotEmpty && !updated.contains(clean)) {
        updated.add(clean);
      }
    }

    _inputCtrl.clear();
    setState(() {
      _isExpanded = true;
    });
    widget.onChanged(updated);
    _focusNode.requestFocus();
  }

  void _removeItem(int index) {
    if (index < 0 || index >= widget.items.length) return;
    if (_editingIndex == index) {
      _editingIndex = null;
    } else if (_editingIndex != null && _editingIndex! > index) {
      _editingIndex = _editingIndex! - 1;
    }
    final updated = List<String>.from(widget.items)..removeAt(index);
    widget.onChanged(updated);
  }

  void _clearAll() {
    _editingIndex = null;
    widget.onChanged(const []);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final bgColor = isDark ? const Color(0xFF22242B) : const Color(0xFFFAFAFC);
    final borderColor = isDark ? const Color(0xFF33353F) : Colors.grey.shade300;

    return Container(
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor, width: 0.8),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Barra de título con chevron, contador y botón de limpiar
          Row(
            children: [
              // Icono principal
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: widget.color.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Icon(widget.icon, size: 16, color: widget.color),
              ),
              const SizedBox(width: 8),

              // Área clickeable del título para colapsar/expandir
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: widget.collapsible
                      ? () => setState(() => _isExpanded = !_isExpanded)
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            widget.title,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: widget.color.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            '${widget.items.length}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: widget.color,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              if (widget.trailingHeaderAction != null) ...[
                widget.trailingHeaderAction!,
                const SizedBox(width: 4),
              ],
              if (widget.items.isNotEmpty) ...[
                Tooltip(
                  message: 'Copiar todos los nombres',
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      minimumSize: const Size(50, 26),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(Icons.copy_all_rounded, size: 14),
                    label: const Text('Copiar', style: TextStyle(fontSize: 11)),
                    onPressed: _copyAllItems,
                  ),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    minimumSize: const Size(50, 26),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.clear_all_rounded, size: 14),
                  label: const Text('Limpiar', style: TextStyle(fontSize: 11)),
                  onPressed: _clearAll,
                ),
              ],

              // Botón chevron para colapsar/expandir
              if (widget.collapsible) ...[
                const SizedBox(width: 2),
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => setState(() => _isExpanded = !_isExpanded),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: AnimatedRotation(
                      turns: _isExpanded ? 0.0 : -0.25,
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOutCubic,
                      child: Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 20,
                        color: isDark ? Colors.white70 : Colors.black54,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),

          // Contenido colapsable (campo de agregar y lista de chips)
          AnimatedCrossFade(
            crossFadeState: _isExpanded
                ? CrossFadeState.showFirst
                : CrossFadeState.showSecond,
            duration: const Duration(milliseconds: 220),
            sizeCurve: Curves.easeOutCubic,
            firstCurve: Curves.easeOutCubic,
            secondCurve: Curves.easeInCubic,
            secondChild: const SizedBox(width: double.infinity, height: 0),
            firstChild: !_isExpanded
                ? const SizedBox.shrink()
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 10),

                      // Campo para agregar elementos
                      Row(
                        children: [
                          Expanded(
                            child: SizedBox(
                              height: 36,
                              child: TextField(
                                controller: _inputCtrl,
                                focusNode: _focusNode,
                                onSubmitted: (_) => _addItemFromInput(),
                                style: const TextStyle(fontSize: 12.5),
                                decoration: InputDecoration(
                                  hintText: widget.hintText,
                                  hintStyle: TextStyle(
                                    fontSize: 12,
                                    color: isDark
                                        ? Colors.grey.shade400
                                        : Colors.grey.shade500,
                                  ),
                                  prefixIcon: const Icon(
                                    Icons.add_rounded,
                                    size: 17,
                                  ),
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 0,
                                  ),
                                  filled: true,
                                  fillColor: isDark
                                      ? const Color(0xFF1E1F25)
                                      : Colors.white,
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: BorderSide(color: borderColor),
                                  ),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: BorderSide(color: borderColor),
                                  ),
                                  focusedBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: BorderSide(
                                      color: widget.color,
                                      width: 1.2,
                                    ),
                                  ),
                                  suffixIcon: _inputCtrl.text.isNotEmpty
                                      ? IconButton(
                                          icon: const Icon(
                                            Icons.clear,
                                            size: 14,
                                          ),
                                          onPressed: () => setState(
                                            () => _inputCtrl.clear(),
                                          ),
                                        )
                                      : null,
                                ),
                                onChanged: (_) => setState(() {}),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.tonalIcon(
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 0,
                              ),
                              minimumSize: const Size(60, 36),
                            ),
                            icon: const Icon(Icons.add, size: 16),
                            label: const Text(
                              'Agregar',
                              style: TextStyle(fontSize: 12),
                            ),
                            onPressed: _inputCtrl.text.trim().isNotEmpty
                                ? _addItemFromInput
                                : null,
                          ),
                        ],
                      ),

                      const SizedBox(height: 10),

                      // Contenedor de Chips o estado vacío
                      if (widget.items.isEmpty)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            vertical: 12,
                            horizontal: 8,
                          ),
                          decoration: BoxDecoration(
                            color: isDark
                                ? Colors.black.withValues(alpha: 0.15)
                                : Colors.grey.shade100,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: isDark
                                  ? Colors.white10
                                  : Colors.grey.shade300,
                              style: BorderStyle.solid,
                            ),
                          ),
                          child: Text(
                            widget.emptyMessage ??
                                'No hay elementos agregados. Escribe o pega texto arriba y presiona Enter.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontStyle: FontStyle.italic,
                              color: isDark
                                  ? Colors.grey.shade400
                                  : Colors.grey.shade600,
                            ),
                          ),
                        )
                      else
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: List.generate(widget.items.length, (idx) {
                            final item = widget.items[idx];
                            final isEditing = _editingIndex == idx;

                            if (isEditing) {
                              return Container(
                                decoration: BoxDecoration(
                                  color: isDark
                                      ? const Color(0xFF1E1F25)
                                      : Colors.white,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: widget.color,
                                    width: 1.2,
                                  ),
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(
                                      width: (item.length * 7.5 + 36).clamp(
                                        110.0,
                                        320.0,
                                      ),
                                      height: 24,
                                      child: KeyboardListener(
                                        focusNode: FocusNode(
                                          skipTraversal: true,
                                          canRequestFocus: false,
                                        ),
                                        onKeyEvent: (event) {
                                          if (event is KeyDownEvent &&
                                              event.logicalKey ==
                                                  LogicalKeyboardKey.escape) {
                                            _cancelEdit();
                                          }
                                        },
                                        child: TextField(
                                          controller: _editCtrl,
                                          focusNode: _editFocusNode,
                                          autofocus: true,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                            color: isDark
                                                ? Colors.white
                                                : Colors.grey.shade900,
                                          ),
                                          decoration: const InputDecoration(
                                            isDense: true,
                                            contentPadding:
                                                EdgeInsets.symmetric(
                                                  horizontal: 2,
                                                  vertical: 4,
                                                ),
                                            border: InputBorder.none,
                                          ),
                                          onSubmitted: (_) => _commitEdit(),
                                        ),
                                      ),
                                    ),
                                    Tooltip(
                                      message: 'Guardar (Enter)',
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(12),
                                        onTap: _commitEdit,
                                        child: Padding(
                                          padding: const EdgeInsets.all(2),
                                          child: Icon(
                                            Icons.check_rounded,
                                            size: 14,
                                            color: widget.color,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Tooltip(
                                      message: 'Cancelar (Esc)',
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(12),
                                        onTap: _cancelEdit,
                                        child: Padding(
                                          padding: const EdgeInsets.all(2),
                                          child: Icon(
                                            Icons.close_rounded,
                                            size: 14,
                                            color: isDark
                                                ? Colors.white70
                                                : Colors.black54,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }

                            return Container(
                              decoration: BoxDecoration(
                                color: widget.color.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: widget.color.withValues(alpha: 0.35),
                                  width: 0.8,
                                ),
                              ),
                              padding: const EdgeInsets.only(
                                left: 8,
                                right: 3,
                                top: 2,
                                bottom: 2,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (widget.itemPrefix != null) ...[
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 1,
                                      ),
                                      margin: const EdgeInsets.only(right: 4),
                                      decoration: BoxDecoration(
                                        color: widget.color.withValues(
                                          alpha: 0.15,
                                        ),
                                        borderRadius: BorderRadius.circular(3),
                                        border: Border.all(
                                          color: widget.color.withValues(
                                            alpha: 0.4,
                                          ),
                                          width: 0.6,
                                        ),
                                      ),
                                      child: Text(
                                        widget.itemPrefix!,
                                        style: TextStyle(
                                          fontSize: 9.5,
                                          fontWeight: FontWeight.bold,
                                          fontFamily: 'Consolas, monospace',
                                          color: widget.color,
                                        ),
                                      ),
                                    ),
                                  ],
                                  Tooltip(
                                    message: widget.onItemTap != null
                                        ? 'Clic para abrir · Doble clic para editar nombre'
                                        : 'Doble clic para editar nombre',
                                    waitDuration: const Duration(
                                      milliseconds: 500,
                                    ),
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(4),
                                      onTap: widget.onItemTap != null
                                          ? () => widget.onItemTap!(item)
                                          : null,
                                      onDoubleTap: () => _startEditing(idx),
                                      child: Text(
                                        item,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          decoration: widget.onItemTap != null
                                              ? TextDecoration.underline
                                              : TextDecoration.none,
                                          decorationStyle:
                                              TextDecorationStyle.dotted,
                                          color: isDark
                                              ? Colors.white
                                              : Colors.grey.shade900,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  if (widget.onItemTap != null) ...[
                                    Tooltip(
                                      message: 'Abrir "$item"',
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(12),
                                        onTap: () => widget.onItemTap!(item),
                                        child: Padding(
                                          padding: const EdgeInsets.all(2),
                                          child: Icon(
                                            Icons.open_in_new_rounded,
                                            size: 13,
                                            color: widget.color,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                  Tooltip(
                                    message: 'Copiar "$item"',
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(12),
                                      onTap: () => _copyItemName(item),
                                      child: Padding(
                                        padding: const EdgeInsets.all(2),
                                        child: Icon(
                                          Icons.content_copy_rounded,
                                          size: 13,
                                          color: isDark
                                              ? Colors.white70
                                              : Colors.black54,
                                        ),
                                      ),
                                    ),
                                  ),
                                  Tooltip(
                                    message: 'Eliminar "$item"',
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(12),
                                      onTap: () => _removeItem(idx),
                                      child: Padding(
                                        padding: const EdgeInsets.all(2),
                                        child: Icon(
                                          Icons.close_rounded,
                                          size: 14,
                                          color: isDark
                                              ? Colors.white70
                                              : Colors.black54,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
