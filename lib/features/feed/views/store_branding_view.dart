import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:teknoycart/core/supabase_client.dart';
import 'package:teknoycart/core/theme.dart';
import 'package:teknoycart/features/feed/services/store_branding_service.dart';

/// Lets a seller set their store logo, banner and description (SRS FR-04).
/// Pictures save as soon as they are picked; the description saves with the
/// Save button.
class StoreBrandingView extends StatefulWidget {
  final String sellerId;

  const StoreBrandingView({super.key, required this.sellerId});

  @override
  State<StoreBrandingView> createState() => _StoreBrandingViewState();
}

class _StoreBrandingViewState extends State<StoreBrandingView> {
  final _service = StoreBrandingService(SupabaseConfig.client);
  final _descriptionController = TextEditingController();

  StoreBranding _branding = const StoreBranding();
  bool _loading = true;
  String? _loadError;
  StoreImageKind? _uploading;
  bool _savingDescription = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _descriptionController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final branding = await _service.load(widget.sellerId);
      if (!mounted) return;
      setState(() {
        _branding = branding;
        _descriptionController.text = branding.description ?? '';
        _loading = false;
      });
    } catch (e) {
      debugPrint('STORE_BRANDING_LOAD: $e');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = 'Your store details could not be loaded.';
      });
    }
  }

  Future<void> _changeImage(StoreImageKind kind) async {
    if (_uploading != null) return;
    final XFile? picked;
    try {
      picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        imageQuality: 80,
        maxWidth: kind == StoreImageKind.banner ? 1280 : 512,
        maxHeight: kind == StoreImageKind.banner ? 720 : 512,
      );
    } catch (e) {
      _showMessage('Could not open your gallery: $e', isError: true);
      return;
    }
    if (picked == null) return;

    setState(() => _uploading = kind);
    try {
      final url = await _service.uploadImage(picked, kind);
      if (!mounted) return;
      setState(() {
        _branding = StoreBranding(
          storeName: _branding.storeName,
          description: _branding.description,
          logoUrl: kind == StoreImageKind.logo ? url : _branding.logoUrl,
          bannerUrl: kind == StoreImageKind.banner ? url : _branding.bannerUrl,
        );
      });
      _showMessage(kind == StoreImageKind.logo
          ? 'Store logo updated.'
          : 'Store banner updated.');
    } catch (e) {
      debugPrint('STORE_IMAGE_UPLOAD: $e');
      _showMessage(_errorMessage(e, 'Your picture could not be uploaded. Please try again.'),
          isError: true);
    } finally {
      if (mounted) setState(() => _uploading = null);
    }
  }

  Future<void> _saveDescription() async {
    if (_savingDescription) return;
    FocusScope.of(context).unfocus();
    setState(() => _savingDescription = true);
    try {
      await _service.saveDescription(_descriptionController.text);
      if (!mounted) return;
      final text = _descriptionController.text.trim();
      setState(() {
        _branding = StoreBranding(
          storeName: _branding.storeName,
          description: text.isEmpty ? null : text,
          logoUrl: _branding.logoUrl,
          bannerUrl: _branding.bannerUrl,
        );
      });
      _showMessage('Store description saved.');
    } catch (e) {
      debugPrint('STORE_DESCRIPTION_SAVE: $e');
      _showMessage(_errorMessage(e, 'Your description could not be saved. Please try again.'),
          isError: true);
    } finally {
      if (mounted) setState(() => _savingDescription = false);
    }
  }

  static String _errorMessage(Object e, String fallback) {
    if (e is StateError) return e.message;
    if (e is ArgumentError) return e.message.toString();
    return fallback;
  }

  void _showMessage(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? TeknoyTheme.error : TeknoyTheme.success,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: isDark ? TeknoyTheme.darkBg : TeknoyTheme.lightBg,
      appBar: AppBar(
        backgroundColor: TeknoyTheme.citMaroon,
        foregroundColor: Colors.white,
        elevation: 0,
        title: const Text(
          'Store Branding',
          style: TextStyle(fontFamily: 'Outfit', fontWeight: FontWeight.bold),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: TeknoyTheme.citMaroon))
          : _loadError != null
              ? _buildLoadError()
              : _buildForm(isDark),
    );
  }

  Widget _buildLoadError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_loadError!, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _load, child: const Text('Try Again')),
          ],
        ),
      ),
    );
  }

  Widget _buildForm(bool isDark) {
    final subtle = isDark ? Colors.white70 : Colors.black54;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Text(
          'Buyers see these on your storefront page.',
          style: TextStyle(fontFamily: 'Inter', fontSize: 13, color: subtle),
        ),
        const SizedBox(height: 16),
        _sectionLabel('Banner'),
        const SizedBox(height: 8),
        _buildBannerPicker(isDark),
        const SizedBox(height: 24),
        _sectionLabel('Logo'),
        const SizedBox(height: 8),
        _buildLogoPicker(isDark, subtle),
        const SizedBox(height: 24),
        _sectionLabel('Description'),
        const SizedBox(height: 8),
        TextField(
          controller: _descriptionController,
          maxLength: StoreBrandingService.maxDescriptionLength,
          maxLines: 4,
          minLines: 3,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            hintText: 'What do you sell? When and where do you usually meet buyers?',
            filled: true,
            fillColor: isDark ? TeknoyTheme.darkSurface : Colors.white,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 48,
          child: ElevatedButton(
            onPressed: _savingDescription ? null : _saveDescription,
            style: ElevatedButton.styleFrom(
              backgroundColor: TeknoyTheme.citMaroon,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            child: _savingDescription
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Text(
                    'Save Description',
                    style: TextStyle(fontFamily: 'Outfit', fontWeight: FontWeight.bold),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _sectionLabel(String text) => Text(
        text,
        style: const TextStyle(
          fontFamily: 'Outfit',
          fontSize: 16,
          fontWeight: FontWeight.bold,
        ),
      );

  Widget _buildBannerPicker(bool isDark) {
    final url = _branding.bannerUrl;
    final uploading = _uploading == StoreImageKind.banner;

    return Semantics(
      button: true,
      label: url == null ? 'Add store banner' : 'Change store banner',
      child: GestureDetector(
        onTap: () => _changeImage(StoreImageKind.banner),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: AspectRatio(
            aspectRatio: 16 / 7,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Container(color: TeknoyTheme.citMaroon),
                if (url != null)
                  Image.network(
                    url,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                Container(color: Colors.black.withValues(alpha: url == null ? 0.0 : 0.25)),
                Center(
                  child: uploading
                      ? const CircularProgressIndicator(color: Colors.white)
                      : _pickerHint(
                          url == null ? 'Add Banner' : 'Change Banner',
                          Icons.panorama_outlined,
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLogoPicker(bool isDark, Color subtle) {
    final url = _branding.logoUrl;
    final uploading = _uploading == StoreImageKind.logo;

    return Row(
      children: [
        Semantics(
          button: true,
          label: url == null ? 'Add store logo' : 'Change store logo',
          child: GestureDetector(
            onTap: () => _changeImage(StoreImageKind.logo),
            child: Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: isDark ? TeknoyTheme.darkBorder : TeknoyTheme.lightBorder,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: uploading
                  ? const Center(
                      child: CircularProgressIndicator(color: TeknoyTheme.citMaroon),
                    )
                  : StoreLogo(url: url, size: 88),
            ),
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              OutlinedButton.icon(
                onPressed: _uploading != null ? null : () => _changeImage(StoreImageKind.logo),
                icon: const Icon(Icons.photo_library_outlined, size: 18),
                label: Text(url == null ? 'Add Logo' : 'Change Logo'),
                style: OutlinedButton.styleFrom(foregroundColor: TeknoyTheme.citMaroon),
              ),
              const SizedBox(height: 4),
              Text(
                'Square pictures look best.',
                style: TextStyle(fontFamily: 'Inter', fontSize: 12, color: subtle),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _pickerHint(String label, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white, size: 18),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
              fontFamily: 'Outfit',
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

/// A store's logo, or the shop icon when there is none or it fails to load.
class StoreLogo extends StatelessWidget {
  final String? url;
  final double size;

  const StoreLogo({super.key, required this.url, required this.size});

  @override
  Widget build(BuildContext context) {
    final fallback = Center(
      child: Icon(
        Icons.storefront_rounded,
        color: TeknoyTheme.citMaroon,
        size: size * 0.53,
      ),
    );
    final logo = url;
    if (logo == null) return fallback;
    return Image.network(
      logo,
      width: size,
      height: size,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => fallback,
    );
  }
}
