import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'inventory_api.dart';

void main() => runApp(const DigitalDiveInventoryApp());

typedef InventoryApiFactory = InventoryApi Function(String server);

class DigitalDiveInventoryApp extends StatefulWidget {
  const DigitalDiveInventoryApp({super.key, this.apiFactory = InventoryApi.new});
  final InventoryApiFactory apiFactory;

  @override
  State<DigitalDiveInventoryApp> createState() =>
      _DigitalDiveInventoryAppState();
}

class _DigitalDiveInventoryAppState extends State<DigitalDiveInventoryApp>
    with WidgetsBindingObserver {
  InventoryApi? _api;
  InventorySession? _session;
  ThemeMode _themeMode = ThemeMode.system;
  bool _checkingSession = false;
  int _loadingGeneration = 0;
  String? _notice;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _api?.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _api != null) {
      _validateSession();
    }
  }

  ThemeData _theme(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
        seedColor: const Color(0xFF137968), brightness: brightness);
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHighest,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: scheme.outlineVariant),
          borderRadius: BorderRadius.circular(16),
        ),
      ),
    );
  }

  void _signedIn(InventoryApi api, InventorySession session) {
    if (!mounted) {
      api.close();
      return;
    }
    _api?.close();
    setState(() {
      _api = api;
      _session = session;
      _notice = null;
      _checkingSession = false;
    });
  }

  void _clearSession(String? notice) {
    _api?.close();
    if (!mounted) return;
    setState(() {
      _api = null;
      _session = null;
      _checkingSession = false;
      _notice = notice;
      _loadingGeneration++;
    });
  }

  Future<void> _validateSession() async {
    final api = _api;
    if (api == null || _checkingSession) return;
    setState(() => _checkingSession = true);
    try {
      final fresh = await api.refreshSession();
      if (!mounted || _api != api) return;
      setState(() {
        _session = fresh;
        _loadingGeneration++;
        _checkingSession = false;
      });
    } on InventoryException catch (error) {
      if (_api == api) _clearSession(error.message);
    } catch (_) {
      if (_api == api) _clearSession('Session could not be verified.');
    }
  }

  Future<void> _signOut() async {
    final api = _api;
    if (api == null || _checkingSession) return;
    setState(() => _checkingSession = true);
    String? notice;
    try {
      await api.signOut();
    } catch (_) {
      notice = 'Signed out on this device. Server logout could not be confirmed.';
    }
    if (_api == api) _clearSession(notice);
  }

  void _toggleTheme() {
    setState(() {
      final isDark = _themeMode == ThemeMode.dark ||
          (_themeMode == ThemeMode.system &&
              WidgetsBinding.instance.platformDispatcher.platformBrightness ==
                  Brightness.dark);
      _themeMode = isDark ? ThemeMode.light : ThemeMode.dark;
    });
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Digital Dive Inventory',
        debugShowCheckedModeBanner: false,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        themeMode: _themeMode,
        home: _api == null || _session == null
            ? _LoginScreen(
                apiFactory: widget.apiFactory,
                onSignedIn: _signedIn,
                onTheme: _toggleTheme,
                notice: _notice,
              )
            : _checkingSession
                ? const Scaffold(
                    body: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(),
                          SizedBox(height: 16),
                          Text('Verifying subscription…'),
                        ],
                      ),
                    ),
                  )
                : _InventoryShell(
                    key: ValueKey(_loadingGeneration),
                    api: _api!,
                    session: _session!,
                    onRefreshSession: _validateSession,
                    onSignOut: _signOut,
                    onTheme: _toggleTheme,
                    onAccessLost: _clearSession,
                  ),
      );
}

class _LoginScreen extends StatefulWidget {
  const _LoginScreen({
    required this.apiFactory,
    required this.onSignedIn,
    required this.onTheme,
    this.notice,
  });
  final InventoryApiFactory apiFactory;
  final void Function(InventoryApi, InventorySession) onSignedIn;
  final VoidCallback onTheme;
  final String? notice;

  @override
  State<_LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<_LoginScreen> {
  final _form = GlobalKey<FormState>();
  final _server = TextEditingController(text: defaultServer);
  final _login = TextEditingController();
  final _password = TextEditingController();
  bool _working = false;
  bool _hidden = true;
  String? _error;

  @override
  void dispose() {
    _server.dispose();
    _login.dispose();
    _password.clear();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_working || !_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _working = true;
      _error = null;
    });
    InventoryApi? pending;
    final password = _password.text;
    _password.clear();
    try {
      pending = widget.apiFactory(_server.text);
      final session = await pending.signIn(_login.text.trim(), password);
      if (!mounted) {
        pending.close();
        return;
      }
      widget.onSignedIn(pending, session);
    } on InventoryException catch (error) {
      pending?.close();
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      pending?.close();
      if (mounted) setState(() => _error = 'Unable to sign in securely.');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final notice = _error ?? widget.notice;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Digital Dive'),
        actions: [
          IconButton(
              tooltip: 'Toggle light or dark mode',
              onPressed: widget.onTheme,
              icon: const Icon(Icons.contrast)),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Form(
                key: _form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                            color: colors.primaryContainer,
                            borderRadius: BorderRadius.circular(18)),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Icon(Icons.inventory_2_outlined,
                              size: 44, color: colors.onPrimaryContainer),
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text('Inventory, on the move.',
                        style: Theme.of(context).textTheme.headlineMedium),
                    const SizedBox(height: 8),
                    const Text(
                        'Sign in using your existing Inventory employee account. Your license controls access.'),
                    const SizedBox(height: 24),
                    TextFormField(
                      key: const ValueKey('server'),
                      enabled: !_working,
                      controller: _server,
                      keyboardType: TextInputType.url,
                      autofillHints: const [],
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: 'Inventory HTTPS server',
                        prefixIcon: Icon(Icons.lock_outline),
                      ),
                      validator: (value) {
                        try {
                          inventoryOrigin(value ?? '');
                          return null;
                        } on InventoryException catch (error) {
                          return error.message;
                        }
                      },
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      key: const ValueKey('login'),
                      enabled: !_working,
                      controller: _login,
                      autocorrect: false,
                      textInputAction: TextInputAction.next,
                      autofillHints: const [],
                      decoration: const InputDecoration(
                          labelText: 'Login', prefixIcon: Icon(Icons.person_outline)),
                      validator: (value) => value == null || value.trim().isEmpty
                          ? 'Enter your login'
                          : null,
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      key: const ValueKey('password'),
                      enabled: !_working,
                      controller: _password,
                      obscureText: _hidden,
                      enableSuggestions: false,
                      autocorrect: false,
                      autofillHints: const [],
                      onFieldSubmitted: (_) => _submit(),
                      decoration: InputDecoration(
                        labelText: 'Password',
                        prefixIcon: const Icon(Icons.key_outlined),
                        suffixIcon: IconButton(
                          tooltip: _hidden ? 'Show password' : 'Hide password',
                          icon: Icon(_hidden ? Icons.visibility : Icons.visibility_off),
                          onPressed: () => setState(() => _hidden = !_hidden),
                        ),
                      ),
                      validator: (value) => value == null || value.isEmpty
                          ? 'Enter your password'
                          : null,
                    ),
                    if (notice != null) ...[
                      const SizedBox(height: 16),
                      Semantics(
                        liveRegion: true,
                        child: Text(notice,
                            style: TextStyle(color: colors.error)),
                      ),
                    ],
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      key: const ValueKey('signIn'),
                      onPressed: _working ? null : _submit,
                      icon: _working
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.login),
                      label: Text(_working ? 'Signing in…' : 'Sign in'),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Only enter credentials for your trusted Inventory server. No passwords, sales or product data are saved by this app.',
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

enum _Section { home, products, stock, sales }

extension _SectionInfo on _Section {
  String get label => switch (this) {
        _Section.home => 'Home',
        _Section.products => 'Products',
        _Section.stock => 'Stock',
        _Section.sales => 'Sales',
      };
  IconData get icon => switch (this) {
        _Section.home => Icons.dashboard_outlined,
        _Section.products => Icons.qr_code_2_outlined,
        _Section.stock => Icons.warehouse_outlined,
        _Section.sales => Icons.receipt_long_outlined,
      };
}

class _InventoryShell extends StatefulWidget {
  const _InventoryShell({
    super.key,
    required this.api,
    required this.session,
    required this.onRefreshSession,
    required this.onSignOut,
    required this.onTheme,
    required this.onAccessLost,
  });
  final InventoryApi api;
  final InventorySession session;
  final VoidCallback onRefreshSession, onSignOut, onTheme;
  final ValueChanged<String> onAccessLost;

  @override
  State<_InventoryShell> createState() => _InventoryShellState();
}

class _InventoryShellState extends State<_InventoryShell> {
  _Section _section = _Section.home;
  List<_Section> get _sections => [
        _Section.home,
        if (widget.session.has('products.View')) _Section.products,
        if (widget.session.has('stock.View')) _Section.stock,
        if (widget.session.has('sales.View')) _Section.sales,
      ];

  Future<void> _openPos() async {
    final url = widget.api.webPosUrl;
    final proceed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Open web POS'),
            content: const Text(
                'The native app is read-only. The browser will open the existing secure sales page. Sign in separately; your mobile session is not transferred. After signing in, choose New Sale if needed.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel')),
              FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Open browser')),
            ],
          ),
        ) ??
        false;
    if (!proceed || !mounted) return;
    var opened = false;
    try {
      opened = await launchUrl(url, mode: LaunchMode.externalApplication);
    } catch (_) {
      // A device without a system browser may still copy the trusted URL.
    }
    if (!mounted || opened) return;
    final copy = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Browser not available'),
        content: SelectableText(url.toString()),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Close')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Copy address')),
        ],
      ),
    );
    if (copy == true) await Clipboard.setData(ClipboardData(text: url.toString()));
  }

  Widget _body(_Section section) => switch (section) {
        _Section.home => _HomeScreen(
            host: widget.api.origin.host,
            sections: _sections,
            canOpenPos: widget.session.has('sales.Add'),
            onSelect: (section) => setState(() => _section = section),
            openPos: _openPos,
            refresh: widget.onRefreshSession,
          ),
        _Section.products => _PagedScreen<ProductRow>(
            key: const ValueKey('product-list'),
            title: 'Product catalog',
            searchLabel: 'Search name or barcode',
            load: (page, q) => widget.api.products(page: page, q: q),
            builder: (context, row) => _ProductCard(product: row, stockView: false),
            accessLost: widget.onAccessLost,
          ),
        _Section.stock => _PagedScreen<ProductRow>(
            key: const ValueKey('stock-list'),
            title: 'Stock on hand',
            searchLabel: 'Search name or barcode',
            load: (page, q) => widget.api.stock(page: page, q: q),
            builder: (context, row) => _ProductCard(product: row, stockView: true),
            accessLost: widget.onAccessLost,
          ),
        _Section.sales => _PagedScreen<SaleRow>(
            key: const ValueKey('sales-list'),
            title: 'Sales records',
            load: (page, _) => widget.api.sales(page: page),
            builder: (context, row) => _SaleCard(sale: row),
            accessLost: widget.onAccessLost,
          ),
      };

  @override
  Widget build(BuildContext context) {
    final sections = _sections;
    final index = sections.indexOf(_section);
    final selected = index < 0 ? 0 : index;
    final section = sections[selected];
    return Scaffold(
      appBar: AppBar(
        title: Text(section.label),
        actions: [
          IconButton(
              tooltip: 'Verify access',
              onPressed: widget.onRefreshSession,
              icon: const Icon(Icons.verified_user_outlined)),
          IconButton(
              tooltip: 'Toggle light or dark mode',
              onPressed: widget.onTheme,
              icon: const Icon(Icons.contrast)),
          IconButton(
              key: const ValueKey('signOut'),
              tooltip: 'Sign out',
              onPressed: widget.onSignOut,
              icon: const Icon(Icons.logout)),
        ],
      ),
      body: SafeArea(child: _body(section)),
      bottomNavigationBar: sections.length < 2
          ? null
          : NavigationBar(
              selectedIndex: selected,
              onDestinationSelected: (i) => setState(() => _section = sections[i]),
              destinations: [
                for (final s in sections)
                  NavigationDestination(icon: Icon(s.icon), label: s.label)
              ],
            ),
    );
  }
}

class _HomeScreen extends StatelessWidget {
  const _HomeScreen({
    required this.host,
    required this.sections,
    required this.canOpenPos,
    required this.onSelect,
    required this.openPos,
    required this.refresh,
  });
  final String host;
  final List<_Section> sections;
  final bool canOpenPos;
  final ValueChanged<_Section> onSelect;
  final VoidCallback openPos, refresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          color: colors.primaryContainer,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.shield_outlined,
                    size: 32, color: colors.onPrimaryContainer),
                const SizedBox(height: 12),
                Text('Your Inventory workspace',
                    style: theme.textTheme.headlineSmall
                        ?.copyWith(color: colors.onPrimaryContainer)),
                const SizedBox(height: 6),
                Text(host,
                    style: TextStyle(color: colors.onPrimaryContainer),
                    overflow: TextOverflow.ellipsis),
                const SizedBox(height: 10),
                Text('Subscription checked · Connected account',
                    style: TextStyle(color: colors.onPrimaryContainer)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 18),
        Text('Available features', style: theme.textTheme.titleLarge),
        const SizedBox(height: 6),
        if (sections.length == 1)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                  'No mobile viewing features are enabled for this license. Contact your Inventory owner to adjust your permissions.'),
            ),
          ),
        for (final section in sections.where((s) => s != _Section.home))
          Card(
            child: ListTile(
              leading: Icon(section.icon, color: colors.primary),
              title: Text(section.label),
              subtitle: const Text('View records from the connected server'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => onSelect(section),
            ),
          ),
        if (canOpenPos)
          Card(
            child: ListTile(
              leading: Icon(Icons.point_of_sale, color: colors.primary),
              title: const Text('Open web POS'),
              subtitle: const Text('Create a sale in your browser · separate sign-in'),
              trailing: const Icon(Icons.open_in_new),
              onTap: openPos,
            ),
          ),
        const SizedBox(height: 14),
        const Text(
            'Mobile lists are read-only. Sales, returns, stock adjustments and other edits use the existing web application. Data is fetched from the server, never demo data.'),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: refresh,
          icon: const Icon(Icons.refresh),
          label: const Text('Check subscription and permissions'),
        ),
      ],
    );
  }
}

class _PagedScreen<T> extends StatefulWidget {
  const _PagedScreen({
    super.key,
    required this.title,
    this.searchLabel,
    required this.load,
    required this.builder,
    required this.accessLost,
  });
  final String title;
  final String? searchLabel;
  final Future<InventoryPage<T>> Function(int page, String query) load;
  final Widget Function(BuildContext context, T row) builder;
  final ValueChanged<String> accessLost;
  @override
  State<_PagedScreen<T>> createState() => _PagedScreenState<T>();
}

class _PagedScreenState<T> extends State<_PagedScreen<T>> {
  final _query = TextEditingController();
  final _items = <T>[];
  String? _error;
  bool _loading = false, _hasMore = false;
  int _page = 0;
  String _appliedQuery = '';

  @override
  void initState() {
    super.initState();
    _request(reset: true);
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _request({required bool reset}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
      if (reset) {
        _items.clear();
        _page = 0;
        _hasMore = false;
        _appliedQuery = _query.text.trim();
      }
    });
    try {
      final page = await widget.load(_page + 1, _appliedQuery);
      if (!mounted) return;
      setState(() {
        _page = page.page;
        _hasMore = page.hasMore;
        _items.addAll(page.items);
      });
    } on InventoryException catch (error) {
      if (!mounted) return;
      // A revoked view must not leave records still visible.
      setState(() {
        _items.clear();
        _page = 0;
        _hasMore = false;
        _error = error.message;
      });
      if (error.accessLost) widget.accessLost(error.message);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _items.clear();
        _page = 0;
        _hasMore = false;
        _error = 'Unable to load data from the server.';
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Row(children: [
            Expanded(child: Text(widget.title, style: theme.textTheme.titleLarge)),
            IconButton(
                tooltip: 'Reload records',
                onPressed: _loading ? null : () => _request(reset: true),
                icon: const Icon(Icons.refresh)),
          ]),
        ),
        if (widget.searchLabel != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: TextField(
              controller: _query,
              key: const ValueKey('search'),
              enabled: !_loading,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _request(reset: true),
              maxLength: 100,
              decoration: InputDecoration(
                  counterText: '',
                  labelText: widget.searchLabel,
                  suffixIcon: IconButton(
                    tooltip: 'Search',
                    onPressed: _loading ? null : () => _request(reset: true),
                    icon: const Icon(Icons.search),
                  )),
            ),
          ),
        if (widget.searchLabel != null && _appliedQuery.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('Results for: $_appliedQuery'),
          ),
        if (_loading) const LinearProgressIndicator(),
        if (_error != null)
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Semantics(liveRegion: true, child: Text(_error!)),
                    const SizedBox(height: 16),
                    OutlinedButton(
                        onPressed: () => _request(reset: true),
                        child: const Text('Retry')),
                  ],
                ),
              ),
            ),
          )
        else if (_items.isEmpty && !_loading)
          const Expanded(child: Center(child: Text('No records found.')))
        else
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _request(reset: true),
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                physics: const AlwaysScrollableScrollPhysics(),
                itemCount: _items.length + (_hasMore ? 1 : 0),
                itemBuilder: (context, index) => index == _items.length
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: OutlinedButton(
                            onPressed: _loading
                                ? null
                                : () => _request(reset: false),
                            child: const Text('Load more')),
                      )
                    : widget.builder(context, _items[index]),
              ),
            ),
          ),
      ],
    );
  }
}

String _number(num? value, {int? decimals}) => value == null
    ? 'Not available'
    : decimals == null
        ? value.toString()
        : value.toStringAsFixed(decimals);

class _ProductCard extends StatelessWidget {
  const _ProductCard({required this.product, required this.stockView});
  final ProductRow product;
  final bool stockView;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(product.name, style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text('ID: ${product.id}'
                '${product.barcode == null || product.barcode!.isEmpty ? '' : ' · Barcode: ${product.barcode}'}'),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 6,
              children: [
                if (stockView)
                  Chip(label: Text('Stock: ${_number(product.stock)} pieces')),
                if (!stockView)
                  Chip(label: Text('Sale price: ${_number(product.salePrice, decimals: 2)}')),
                if (product.perPack != null)
                  Chip(label: Text('Per pack: ${_number(product.perPack)}')),
                if (product.saleable != null)
                  Chip(
                    label: Text(product.saleable! ? 'Saleable' : 'Not saleable'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SaleCard extends StatelessWidget {
  const _SaleCard({required this.sale});
  final SaleRow sale;
  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            const Icon(Icons.receipt_long_outlined),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Sale ${sale.id}'),
                  const SizedBox(height: 4),
                  Text(sale.date),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Text(_number(sale.total, decimals: 2),
                style: Theme.of(context).textTheme.titleMedium),
          ],
        ),
      ),
    );
  }
}
