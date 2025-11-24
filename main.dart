import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;

void main() {
  runApp(MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Formulario Accesible',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        useMaterial3: true,
      ),
      home: const AccessibleFormScreen(),
    );
  }
}

class AccessibleFormScreen extends StatefulWidget {
  const AccessibleFormScreen({super.key});
  @override
  State<AccessibleFormScreen> createState() => _AccessibleFormScreenState();
}

class _AccessibleFormScreenState extends State<AccessibleFormScreen> {
  final FlutterTts flutterTts = FlutterTts();
  final _formKey = GlobalKey<FormState>();
  final stt.SpeechToText _speech = stt.SpeechToText(); // micrófono para dictado de campos
  final stt.SpeechToText _navSpeech = stt.SpeechToText(); // micrófono para navegación global

  // Controladores para los campos de texto
  final TextEditingController _nombreController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _telefonoController = TextEditingController();
  final TextEditingController _mensajeController = TextEditingController();

  String _selectedOption = 'Opción 1';
  bool _aceptoTerminos = false;
  bool _isListening = false; // dictado de campo activo
  String _speechLocaleId = 'es-ES';
  bool _isAnnouncing = false; // TTS en curso (anuncio/instrucción)
  int _currentFieldIndex = -1; // índice del campo activo para dictado
  final List<FocusNode> _focusNodes = [
    FocusNode(),
    FocusNode(),
    FocusNode(),
    FocusNode(),
  ];
  TextEditingController? _activeController; // controlador del campo en escucha
  bool _navListening = false; // micrófono de navegación activo

  @override
  void initState() {
    super.initState();
    _initTts();
  }

  _initTts() async {
    await flutterTts.setLanguage("es-ES");
    await flutterTts.setSpeechRate(0.5);
    await flutterTts.setVolume(1.0);
    await flutterTts.awaitSpeakCompletion(true);
  }

  // wrapper para TTS que marca _isAnnouncing para evitar solapamientos
  _speak(String text) async {
    if (text.isEmpty) return;
    if (!mounted) return;
    setState(() => _isAnnouncing = true);
    try {
      await flutterTts.speak(text);
    } finally {
      if (mounted) setState(() => _isAnnouncing = false);
    }
  }

  // ---------- DICTADO DE CAMPOS ----------
  Future<void> _startListening(TextEditingController controller) async {
    // No iniciar si TTS está hablando o si nav mic está activo
    if (_isAnnouncing) return;
    if (_navListening) {
      // Si por alguna razón el micrófono de navegación está activo, deténlo.
      await _stopNavListening();
    }

    // Si ya está escuchando otro campo, deténlo antes
    if (_isListening) {
      await _speech.stop();
      setState(() => _isListening = false);
      _activeController = null;
    }

    // Asegurarnos de detener TTS (para no capturar voz del asistente)
    await flutterTts.stop();
    await Future.delayed(const Duration(milliseconds: 250));

    final available = await _speech.initialize(
      onError: (error) {
        if (mounted) setState(() => _isListening = false);
        _speak("Error de reconocimiento de voz");
      },
      onStatus: (status) async {
        // Cuando speech_to_text informe que no está escuchando, actualizamos estado
        if (status == 'notListening') {
          final wasListening = _isListening;
          if (mounted) setState(() => _isListening = false);
          if (wasListening && _currentFieldIndex >= 0 && _activeController != null) {
            // Si quedaba algo en el controlador, procesar
            final spoken = _activeController!.text.trim();
            final hc = _activeController;
            _activeController = null;
            await _processFinalUtterance(hc!, spoken);
          }
        }
      },
    );

    if (!available) {
      _speak("Reconocimiento de voz no disponible en este dispositivo");
      return;
    }

    // Intentar detectar locale español
    try {
      final locales = await _speech.locales();
      final es = locales.firstWhere(
        (l) => l.localeId.toLowerCase().startsWith('es'),
        orElse: () => locales.first,
      );
      _speechLocaleId = es.localeId;
    } catch (_) {}

    _activeController = controller;
    if (mounted) setState(() => _isListening = true);

    await _speech.listen(
      localeId: _speechLocaleId,
      onResult: (result) {
        if (!mounted) return;
        final recognized = result.recognizedWords.trim();

        // Evitar que comandos de navegación entren aquí (por seguridad)
        // Este micrófono solo escribe en el campo activo.
        controller.text = recognized;
        controller.selection = TextSelection.fromPosition(TextPosition(offset: controller.text.length));

        if (result.finalResult) {
          // Detener explícitamente y procesar
          _speech.stop();
          // no await aquí para no bloquear la UI, pero procesamos inmediatamente
          _processFinalUtterance(controller, recognized);
        }
      },
      listenOptions: stt.SpeechListenOptions(
        listenMode: stt.ListenMode.dictation,
        partialResults: true,
      ),
    );
  }

  Future<void> _stopListening() async {
    if (_isListening) {
      await _speech.stop();
      if (mounted) setState(() => _isListening = false);
      _activeController = null;
      // No hacer speak muy largo para no interferir, pero avisar al usuario
      await _speak("Dictado detenido");
    }
  }

  // Procesa lo escuchado en un campo y decide avanzar o repetir
  Future<void> _processFinalUtterance(TextEditingController controller, String spoken) async {
    // Aseguramos que el dictado esté detenido
    try {
      await _speech.stop();
    } catch (_) {}
    if (mounted) setState(() => _isListening = false);
    _activeController = null;

    final lower = spoken.toLowerCase();
    final norm = lower.replaceAll(RegExp(r'[\.,;:!¿?]+'), '').trim();

    // Comando local del campo
    if (norm.startsWith('borrar')) {
      controller.clear();
      await _speak('Campo borrado');
      // Reiniciar dictado en el mismo campo
      _moveToField(_currentFieldIndex);
      return;
    }

    // Si no hay contenido, pedir al usuario que dicte de nuevo
    if (spoken.trim().isEmpty) {
      await _speak('No se detectó contenido. Por favor, dicte el valor del campo.');
      _moveToField(_currentFieldIndex);
      return;
    }

    // Guardar valor en el campo
    controller.text = spoken.trim();
    controller.selection = TextSelection.fromPosition(TextPosition(offset: controller.text.length));

    // Si todos los campos están llenos después de esto, apagar micrófonos de campo y activar nav mic
    if (_allFieldsFilled()) {
      // Asegurarnos de detener cualquier dictado
      if (_isListening) {
        await _speech.stop();
        if (mounted) setState(() => _isListening = false);
      }
      await _speak('Todos los campos están completos. Activando micrófono de navegación para enviar o editar.');
      // Iniciar micrófono de navegación automáticamente
      await _startNavListening();
      return;
    }

    // Avanzar al siguiente campo
    final next = _currentFieldIndex + 1;
    if (next <= 3) {
      _moveToField(next);
    } else {
      // Final de campos pero aún hay vacíos (por seguridad)
      await _speak('Fin de los campos. Algunos están vacíos. Use el micrófono de navegación para editar o enviar.');
    }
  }

  // ---------- NAVEGACIÓN GLOBAL ----------
  Future<void> _startNavListening() async {
    // No iniciar si TTS está hablando
    if (_isAnnouncing) return;
    // Si hay dictado de campo activo, deténlo primero (evitar solapamientos)
    if (_isListening) {
      await _stopListening();
    }
    if (_navListening) return;

    await flutterTts.stop();
    final available = await _navSpeech.initialize(
      onError: (_) {
        if (mounted) setState(() => _navListening = false);
      },
      onStatus: (status) {
        if (status == 'notListening') {
          if (mounted) setState(() => _navListening = false);
        }
      },
    );

    if (!available) {
      _speak('Micrófono de navegación no disponible');
      return;
    }

    if (mounted) setState(() => _navListening = true);

    await _navSpeech.listen(
      localeId: _speechLocaleId,
      onResult: (result) {
        if (!mounted) return;
        if (result.finalResult) {
          // Nav mic only handles commands (no partials)
          _handleNavCommand(result.recognizedWords.trim());
        }
      },
      listenOptions: stt.SpeechListenOptions(
        listenMode: stt.ListenMode.dictation,
        partialResults: false,
      ),
    );
  }

  Future<void> _stopNavListening() async {
    if (_navListening) {
      await _navSpeech.stop();
      if (mounted) setState(() => _navListening = false);
    }
  }

  // Manejo de comandos globales (navegación / enviar / editar)
  void _handleNavCommand(String raw) async {
    final lower = raw.toLowerCase();
    final norm = lower.replaceAll(RegExp(r'[\.,;:!¿?]+'), '').trim();
    if (norm.isEmpty) return;

    // Si un dictado de campo estaba activo, deténgalo al recibir comando global
    if (_isListening) {
      await _stopListening();
    }

    if (norm.contains('enviar')) {
      _submitForm();
      return;
    }
    if (norm.startsWith('editar nombre')) {
      _moveToField(0);
      return;
    }
    if (norm.startsWith('editar correo') || norm.contains('editar email')) {
      _moveToField(1);
      return;
    }
    if (norm.startsWith('editar teléfono') || norm.contains('editar telefono')) {
      _moveToField(2);
      return;
    }
    if (norm.startsWith('editar mensaje')) {
      _moveToField(3);
      return;
    }
    if (norm.startsWith('siguiente')) {
      // Si no hay campo activo, iniciar en 0
      final target = _currentFieldIndex >= 0 ? _currentFieldIndex + 1 : 0;
      _moveToField(target);
      return;
    }
    if (norm.startsWith('anterior')) {
      final target = _currentFieldIndex >= 0 ? _currentFieldIndex - 1 : 0;
      _moveToField(target);
      return;
    }
    if (norm.startsWith('resumen') || norm.contains('leer resumen')) {
      _readFormSummary();
      return;
    }

    _speak('Comando no reconocido. Puede decir enviar, editar nombre, editar correo, editar teléfono, editar mensaje, siguiente, anterior o resumen.');
  }

  // ---------- NAVEGACIÓN ENTRE CAMPOS ----------
  void _moveToField(int index) async {
    // Normalizar rango
    if (index < 0) index = 0;
    if (index > 3) index = 3;

    // Si hay dictado activo en otro campo, detenerlo antes de mover
    if (_isListening) {
      await _stopListening();
      // Pequeña pausa para que el speech se detenga y TTS no lo capture
      await Future.delayed(const Duration(milliseconds: 250));
    }

    if (mounted) setState(() {
      _currentFieldIndex = index;
    });

    final descriptions = [
      'Campo Nombre completo. Diga su nombre y apellido. Puede decir siguiente para saltar.',
      'Campo Correo electrónico. Diga su correo, por ejemplo ejemplo arroba correo punto com.',
      'Campo Teléfono. Diga su número de contacto o siguiente para saltar.',
      'Campo Mensaje o comentarios. Diga su mensaje. Al terminar puede decir enviar formulario.'
    ];

    _focusNodes[index].requestFocus();

    // Anunciar la instrucción por TTS
    await flutterTts.stop();
    await _speak(descriptions[index]);

    // Espera breve para evitar capturar la voz del TTS
    await Future.delayed(const Duration(milliseconds: 400));

    final controllers = [
      _nombreController,
      _emailController,
      _telefonoController,
      _mensajeController,
    ];

    // Si el campo está vacío, iniciar dictado; si no, avisar y avanzar automáticamente
    if (controllers[index].text.trim().isEmpty) {
      // iniciar dictado de campo
      await _startListening(controllers[index]);
    } else {
      // Campo con contenido: anunciar y avanzar automáticamente (salvo si ya están todos llenos)
      await _speak('El campo ya contiene información. Pasando al siguiente.');
      // pequeña pausa para evitar solapamiento
      await Future.delayed(const Duration(milliseconds: 300));
      // Si se llenaron todos, activar nav mic
      if (_allFieldsFilled()) {
        await _speak('Todos los campos están completos. Activando micrófono de navegación.');
        await _startNavListening();
        return;
      }
      final next = index + 1;
      if (next <= 3) {
        _moveToField(next);
      } else {
        await _speak('Fin de los campos. Use el micrófono de navegación para editar o enviar.');
      }
    }
  }

  bool _allFieldsFilled() {
    return _nombreController.text.trim().isNotEmpty &&
        _emailController.text.trim().isNotEmpty &&
        _telefonoController.text.trim().isNotEmpty &&
        _mensajeController.text.trim().isNotEmpty;
  }

  // ---------- UTILIDADES ----------
  // Función para leer la descripción de un campo
  _readFieldDescription(String fieldName, String description) {
    _speak("Campo $fieldName. $description");
  }

  _submitForm() {
    if (_formKey.currentState!.validate()) {
      if (!_aceptoTerminos) {
        _speak("Debe aceptar los términos y condiciones");
        return;
      }
      _speak("Formulario enviado correctamente. Gracias por registrarse");
      // Aquí iría la lógica real de envío
    } else {
      _speak("Por favor, corrija los errores en el formulario");
    }
  }

  void _readFormSummary() {
    String summary = """
Resumen del formulario.
Nombre: ${_nombreController.text.isEmpty ? 'No ingresado' : _nombreController.text}.
Email: ${_emailController.text.isEmpty ? 'No ingresado' : _emailController.text}.
Teléfono: ${_telefonoController.text.isEmpty ? 'No ingresado' : _telefonoController.text}.
Tipo de consulta: $_selectedOption.
Mensaje: ${_mensajeController.text.isEmpty ? 'No ingresado' : _mensajeController.text}.
Términos: ${_aceptoTerminos ? 'Aceptados' : 'No aceptados'}.
""";
    _speak(summary);
  }

  @override
  void dispose() {
    _nombreController.dispose();
    _emailController.dispose();
    _telefonoController.dispose();
    _mensajeController.dispose();
    // detener micrófonos y TTS
    try {
      _speech.stop();
    } catch (_) {}
    try {
      _navSpeech.stop();
    } catch (_) {}
    try {
      flutterTts.stop();
    } catch (_) {}
    for (final f in _focusNodes) {
      f.dispose();
    }
    super.dispose();
  }

  // ---------- WIDGETS ----------
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('FORMULARIO ACCESIBLE'),
        actions: [
          IconButton(
            icon: Icon(Icons.volume_up),
            onPressed: () => _speak("Formulario de registro. Complete todos los campos marcados como requeridos"),
            tooltip: 'Leer instrucciones',
          ),
          // Micrófono de navegación (comandos globales) separado del dictado de campos.
          IconButton(
            icon: Icon(_navListening ? Icons.hearing_disabled : Icons.hearing),
            tooltip: _navListening ? 'Detener micrófono de navegación' : 'Micrófono de navegación',
            onPressed: () => _navListening ? _stopNavListening() : _startNavListening(),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: EdgeInsets.all(20),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Título con botón de lectura
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Complete el formulario:',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.record_voice_over),
                    onPressed: () => _speak("Formulario de registro. Complete todos los campos marcados con asterisco"),
                  ),
                ],
              ),
              SizedBox(height: 20),

              // Campo Nombre
              _buildTextFieldWithSpeech(
                index: 0,
                controller: _nombreController,
                label: 'Nombre completo *',
                hint: 'Ingrese su nombre completo',
                fieldName: 'Nombre completo',
                description: 'Requerido. Escriba su nombre y apellido',
                validator: (value) {
                  if (value == null || value.isEmpty) {
                    return 'Por favor ingrese su nombre';
                  }
                  return null;
                },
              ),

              SizedBox(height: 15),

              // Campo Email
              _buildTextFieldWithSpeech(
                index: 1,
                controller: _emailController,
                label: 'Correo electrónico *',
                hint: 'ejemplo@correo.com',
                fieldName: 'Correo electrónico',
                description: 'Requerido. Ingrese un email válido',
                keyboardType: TextInputType.emailAddress,
                validator: (value) {
                  if (value == null || value.isEmpty) {
                    return 'Por favor ingrese su email';
                  }
                  if (!value.contains('@')) {
                    return 'Ingrese un email válido';
                  }
                  return null;
                },
              ),

              SizedBox(height: 15),

              // Campo Teléfono
              _buildTextFieldWithSpeech(
                index: 2,
                controller: _telefonoController,
                label: 'Teléfono',
                hint: '+57 300 123 4567',
                fieldName: 'Teléfono',
                description: 'Opcional. Ingrese su número de contacto',
                keyboardType: TextInputType.phone,
              ),

              SizedBox(height: 15),

              // Dropdown con lectura
              _buildDropdownWithSpeech(),

              SizedBox(height: 15),

              // Campo Mensaje
              _buildTextFieldWithSpeech(
                index: 3,
                controller: _mensajeController,
                label: 'Mensaje o comentarios',
                hint: 'Escriba su mensaje aquí...',
                fieldName: 'Mensaje',
                description: 'Opcional. Escriba cualquier comentario adicional',
                maxLines: 4,
              ),

              SizedBox(height: 20),

              // Checkbox términos
              _buildCheckboxWithSpeech(),

              SizedBox(height: 30),

              // Botones de acción
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: _submitForm,
                      icon: Icon(Icons.send),
                      label: Text('ENVIAR FORMULARIO'),
                      style: ElevatedButton.styleFrom(
                        padding: EdgeInsets.symmetric(vertical: 15),
                      ),
                    ),
                  ),
                  SizedBox(width: 10),
                  IconButton(
                    icon: Icon(Icons.volume_up),
                    onPressed: () => _speak("Botón enviar formulario. Presione para enviar la información"),
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.blue,
                      foregroundColor: Colors.white,
                    ),
                  ),
                ],
              ),

              SizedBox(height: 20),

              // Botón para leer todo el formulario
              Center(
                child: OutlinedButton.icon(
                  onPressed: () => _readFormSummary(),
                  icon: Icon(Icons.audio_file),
                  label: Text('LEER RESUMEN DEL FORMULARIO'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTextFieldWithSpeech({
    required int index,
    required TextEditingController controller,
    required String label,
    required String hint,
    required String fieldName,
    required String description,
    TextInputType keyboardType = TextInputType.text,
    int maxLines = 1,
    String? Function(String?)? validator,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            IconButton(
              icon: Icon(Icons.help_outline, size: 18),
              onPressed: () async {
                // si hay dictado activo, detenerlo antes de leer descripción
                if (_isListening) {
                  await _stopListening();
                }
                await _readFieldDescription(fieldName, description);
              },
              tooltip: 'Leer descripción',
            ),
            Semantics(
              label: _isListening && _currentFieldIndex == index
                  ? 'Detener dictado para $fieldName'
                  : 'Iniciar dictado por voz para $fieldName',
              button: true,
              child: IconButton(
                icon: Icon(
                  _isListening && _currentFieldIndex == index ? Icons.mic_off : Icons.mic,
                  size: 20,
                  color: _isListening && _currentFieldIndex == index ? Colors.red : null,
                ),
                tooltip: _isListening && _currentFieldIndex == index ? 'Detener dictado' : 'Dictar por voz',
                onPressed: _isAnnouncing
                    ? null
                    : () async {
                        if (_isListening && _currentFieldIndex == index) {
                          await _stopListening();
                        } else {
                          // Si la navegación está escuchando, detenerla antes de iniciar dictado de campo
                          if (_navListening) {
                            await _stopNavListening();
                          }
                          if (mounted) setState(() => _currentFieldIndex = index);
                          await _startListening(controller);
                        }
                      },
              ),
            ),
            // Botón para borrar rápidamente el campo
            Semantics(
              label: 'Borrar contenido de $fieldName',
              button: true,
              child: IconButton(
                icon: const Icon(Icons.clear, size: 20),
                tooltip: 'Borrar',
                onPressed: () {
                  setState(() {
                    controller.clear();
                  });
                },
              ),
            ),
          ],
        ),
        SizedBox(height: 5),
        TextFormField(
          focusNode: _focusNodes[index],
          controller: controller,
          keyboardType: keyboardType,
          maxLines: maxLines,
          validator: validator,
          decoration: InputDecoration(
            hintText: hint,
            border: OutlineInputBorder(),
            contentPadding: EdgeInsets.all(12),
          ),
          onTap: () {
            // Al tocar inicia la secuencia guiada en este campo
            _moveToField(index);
          },
        ),
      ],
    );
  }

  Widget _buildDropdownWithSpeech() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              'Tipo de consulta *',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            IconButton(
              icon: Icon(Icons.help_outline, size: 18),
              onPressed: () => _speak("Tipo de consulta. Seleccione una opción del menú desplegable"),
              tooltip: 'Leer descripción',
            ),
          ],
        ),
        SizedBox(height: 5),
        DropdownButtonFormField<String>(
          initialValue: _selectedOption,
          items: [
            'Opción 1',
            'Opción 2',
            'Opción 3',
            'Opción 4',
          ].map((String value) {
            return DropdownMenuItem<String>(
              value: value,
              child: Text(value),
            );
          }).toList(),
          onChanged: (newValue) {
            setState(() {
              _selectedOption = newValue!;
            });
            _speak("Seleccionado: $newValue");
          },
          decoration: InputDecoration(
            border: OutlineInputBorder(),
            contentPadding: EdgeInsets.all(12),
          ),
        ),
      ],
    );
  }

  Widget _buildCheckboxWithSpeech() {
    return Row(
      children: [
        Checkbox(
          value: _aceptoTerminos,
          onChanged: (bool? value) {
            setState(() {
              _aceptoTerminos = value!;
            });
            _speak(value! ? "Términos aceptados" : "Términos no aceptados");
          },
        ),
        Expanded(
          child: GestureDetector(
            onTap: () {
              setState(() {
                _aceptoTerminos = !_aceptoTerminos;
              });
              _speak(_aceptoTerminos ? "Términos aceptados" : "Términos no aceptados");
            },
            child: Text(
              'Acepto los términos y condiciones *',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ),
        IconButton(
          icon: Icon(Icons.help_outline, size: 18),
          onPressed: () => _speak("Debe aceptar los términos y condiciones para continuar"),
          tooltip: 'Leer descripción',
        ),
      ],
    );
  }
}
