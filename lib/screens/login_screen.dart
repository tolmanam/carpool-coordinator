import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/matrix_session_service.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _homeserverController = TextEditingController(text: 'https://matrix.org');
  final _deviceNameController =
      TextEditingController(text: 'Carpool Coordinator App');

  bool _isCustomHomeserver = false;
  bool _obscurePassword = true;
  bool _showAdvanced = false;
  bool _isLoading = false;

  Timer? _debounceTimer;
  String? _homeserverFlowStatus;

  @override
  void initState() {
    super.initState();
    _usernameController.addListener(_onUsernameChanged);
    _homeserverController.addListener(_onHomeserverChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkPendingSsoCallbackToken();
    });
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _usernameController.removeListener(_onUsernameChanged);
    _homeserverController.removeListener(_onHomeserverChanged);
    _usernameController.dispose();
    _passwordController.dispose();
    _homeserverController.dispose();
    _deviceNameController.dispose();
    super.dispose();
  }

  Future<void> _checkPendingSsoCallbackToken() async {
    if (!mounted) return;
    final sessionService =
        Provider.of<MatrixSessionService>(context, listen: false);
    final callbackToken =
        sessionService.ssoRedirectHelper.extractLoginToken(Uri.base);
    if (callbackToken == null || callbackToken.isEmpty) return;

    setState(() => _isLoading = true);
    try {
      await sessionService.loginWithToken(
        callbackToken,
        homeserverUrl: sessionService.homeserver,
        initialDeviceDisplayName: _deviceNameController.text.trim(),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'SSO login failed: ${e.toString().replaceAll('Exception: ', '')}',
            ),
            backgroundColor: Colors.red.shade700,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _onUsernameChanged() {
    final text = _usernameController.text;
    if (text.startsWith('@') && text.contains(':')) {
      final sessionService =
          Provider.of<MatrixSessionService>(context, listen: false);
      final domain = sessionService.parseHomeserverDomain(text);
      if (domain != null) {
        final currentClean =
            _homeserverController.text.replaceFirst(RegExp(r'^https?://'), '');
        if (domain != currentClean) {
          final isCustom = domain != 'matrix.org';
          setState(() {
            _homeserverController.text = 'https://$domain';
            _isCustomHomeserver = isCustom;
          });
          if (isCustom) {
            _debounceCheckFlows();
          } else {
            _debounceTimer?.cancel();
            setState(() => _homeserverFlowStatus = null);
          }
        }
      }
    }
  }

  void _onHomeserverChanged() {
    if (!_isCustomHomeserver) return;
    _debounceCheckFlows();
  }

  void _debounceCheckFlows() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 500), () async {
      if (!mounted) return;
      final sessionService =
          Provider.of<MatrixSessionService>(context, listen: false);

      final hsUrl = _homeserverController.text.trim();
      if (hsUrl.isEmpty) {
        setState(() => _homeserverFlowStatus = null);
        return;
      }

      try {
        final discoveredUrl = await sessionService.discoverHomeserver(hsUrl);
        final flowsData =
            await sessionService.getLoginFlows(homeserverUrl: discoveredUrl);
        if (!mounted ||
            !_isCustomHomeserver ||
            _homeserverController.text.trim() != hsUrl) {
          return;
        }
        final flows = (flowsData['flows'] as List<dynamic>?) ?? [];
        final hasPassword = flows.any(
          (f) => f is Map<String, dynamic> && f['type'] == 'm.login.password',
        );
        final hasSso = flows.any(
          (f) => f is Map<String, dynamic> && f['type'] == 'm.login.sso',
        );

        String status;
        if (hasPassword && hasSso) {
          status = 'Password login & SSO available';
        } else if (hasPassword) {
          status = 'Password login available';
        } else if (hasSso) {
          status = 'SSO available';
        } else {
          status = 'Server unreachable';
        }
        setState(() => _homeserverFlowStatus = status);
      } catch (_) {
        if (!mounted ||
            !_isCustomHomeserver ||
            _homeserverController.text.trim() != hsUrl) {
          return;
        }
        setState(() => _homeserverFlowStatus = 'Server unreachable');
      }
    });
  }

  Future<void> _handleLogin() async {
    final username = _usernameController.text.trim();
    final password = _passwordController.text;
    final homeserver = _isCustomHomeserver
        ? _homeserverController.text.trim()
        : 'https://matrix.org';

    if (username.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter your username or Matrix ID')),
      );
      return;
    }
    if (password.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter your password')),
      );
      return;
    }

    final sessionService =
        Provider.of<MatrixSessionService>(context, listen: false);
    setState(() => _isLoading = true);

    try {
      final discoveredUrl = await sessionService.discoverHomeserver(homeserver);
      await sessionService.login(
        username,
        password,
        homeserverUrl: discoveredUrl,
        initialDeviceDisplayName: _deviceNameController.text.trim(),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Login failed: ${e.toString().replaceAll('Exception: ', '')}',
            ),
            backgroundColor: Colors.red.shade700,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handleSSOLogin() async {
    final sessionService =
        Provider.of<MatrixSessionService>(context, listen: false);
    final homeserver = _isCustomHomeserver
        ? _homeserverController.text.trim()
        : 'https://matrix.org';
    setState(() => _isLoading = true);

    try {
      final discoveredUrl = await sessionService.discoverHomeserver(homeserver);
      final flowsData =
          await sessionService.getLoginFlows(homeserverUrl: discoveredUrl);
      final List<dynamic> flows = flowsData['flows'] ?? [];

      Map<String, dynamic>? ssoFlow;
      for (final flow in flows) {
        if (flow is Map<String, dynamic> && flow['type'] == 'm.login.sso') {
          ssoFlow = flow;
          break;
        }
      }

      if (ssoFlow == null) {
        if (!mounted) return;
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'SSO is not available or supported by this homeserver.',
            ),
          ),
        );
        return;
      }

      final List<dynamic> identityProviders =
          ssoFlow['identity_providers'] ?? [];

      if (!mounted) return;
      setState(() => _isLoading = false);

      final token = await showDialog<String>(
        context: context,
        builder: (dialogCtx) => _SsoLoginDialog(
          identityProviders: identityProviders,
          homeserver: discoveredUrl,
          sessionService: sessionService,
        ),
      );

      if (token != null && token.trim().isNotEmpty) {
        setState(() => _isLoading = true);
        try {
          await sessionService.loginWithToken(
            token.trim(),
            homeserverUrl: discoveredUrl,
            initialDeviceDisplayName: _deviceNameController.text.trim(),
          );
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'SSO login failed: ${e.toString().replaceAll('Exception: ', '')}',
                ),
                backgroundColor: Colors.red.shade700,
              ),
            );
          }
        } finally {
          if (mounted) setState(() => _isLoading = false);
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to retrieve SSO login flows: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 32.0),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Card(
                elevation: 2,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(28.0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Icon(
                        Icons.directions_car,
                        size: 48,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Carpool Coordinator',
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Decentralized & Encrypted Group Commutes',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 24),

                      Text(
                        'Homeserver',
                        style: theme.textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: ChoiceChip(
                              label: const Center(child: Text('matrix.org')),
                              selected: !_isCustomHomeserver,
                              onSelected: (selected) {
                                if (selected) {
                                  _debounceTimer?.cancel();
                                  setState(() {
                                    _isCustomHomeserver = false;
                                    _homeserverController.text =
                                        'https://matrix.org';
                                    _homeserverFlowStatus = null;
                                  });
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: ChoiceChip(
                              label: const Center(child: Text('Custom Server')),
                              selected: _isCustomHomeserver,
                              onSelected: (selected) {
                                if (selected) {
                                  setState(() => _isCustomHomeserver = true);
                                  _debounceCheckFlows();
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                      if (_isCustomHomeserver) ...[
                        const SizedBox(height: 12),
                        TextField(
                          controller: _homeserverController,
                          decoration: const InputDecoration(
                            labelText: 'Homeserver URL',
                            hintText: 'https://matrix.example.com',
                            border: OutlineInputBorder(),
                            prefixIcon: Icon(Icons.dns_outlined),
                          ),
                        ),
                        if (_homeserverFlowStatus != null) ...[
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Icon(
                                _homeserverFlowStatus == 'Server unreachable'
                                    ? Icons.error_outline
                                    : Icons.check_circle_outline,
                                size: 16,
                                color:
                                    _homeserverFlowStatus == 'Server unreachable'
                                        ? theme.colorScheme.error
                                        : Colors.green,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  _homeserverFlowStatus!,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: _homeserverFlowStatus ==
                                            'Server unreachable'
                                        ? theme.colorScheme.error
                                        : theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                      const SizedBox(height: 16),

                      TextField(
                        controller: _usernameController,
                        decoration: const InputDecoration(
                          labelText: 'Username or Matrix ID',
                          hintText: '@username:matrix.org',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.person_outline),
                        ),
                        keyboardType: TextInputType.emailAddress,
                      ),
                      const SizedBox(height: 16),

                      TextField(
                        controller: _passwordController,
                        obscureText: _obscurePassword,
                        decoration: InputDecoration(
                          labelText: 'Password',
                          border: const OutlineInputBorder(),
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscurePassword
                                  ? Icons.visibility_off
                                  : Icons.visibility,
                            ),
                            onPressed: () => setState(
                              () => _obscurePassword = !_obscurePassword,
                            ),
                          ),
                        ),
                        onSubmitted: (_) => _handleLogin(),
                      ),
                      const SizedBox(height: 12),

                      InkWell(
                        onTap: () =>
                            setState(() => _showAdvanced = !_showAdvanced),
                        child: Row(
                          children: [
                            Icon(
                              _showAdvanced
                                  ? Icons.expand_less
                                  : Icons.expand_more,
                              size: 18,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              'Device session options',
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (_showAdvanced) ...[
                        const SizedBox(height: 10),
                        TextField(
                          controller: _deviceNameController,
                          decoration: const InputDecoration(
                            labelText: 'Device Display Name',
                            border: OutlineInputBorder(),
                            prefixIcon: Icon(Icons.devices),
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 24),

                      ElevatedButton.icon(
                        onPressed: _isLoading ? null : _handleLogin,
                        icon: _isLoading
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.login),
                        label: const Text('Sign In with Matrix'),
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),

                      OutlinedButton.icon(
                        onPressed: _isLoading ? null : _handleSSOLogin,
                        icon: const Icon(Icons.security, size: 18),
                        label: const Text('Single Sign-On (SSO / OIDC)'),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SsoLoginDialog extends StatefulWidget {
  final List<dynamic> identityProviders;
  final String homeserver;
  final MatrixSessionService sessionService;

  const _SsoLoginDialog({
    required this.identityProviders,
    required this.homeserver,
    required this.sessionService,
  });

  @override
  State<_SsoLoginDialog> createState() => _SsoLoginDialogState();
}

class _SsoLoginDialogState extends State<_SsoLoginDialog> {
  final _tokenController = TextEditingController();
  final _tokenFocusNode = FocusNode();
  String? _selectedIdpId;

  @override
  void dispose() {
    _tokenController.dispose();
    _tokenFocusNode.dispose();
    super.dispose();
  }

  void _onIdpSelected(String? id) {
    setState(() {
      _selectedIdpId = id;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _tokenFocusNode.requestFocus();
    });
  }

  String _extractToken(String rawInput) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return '';
    final parsed = Uri.tryParse(trimmed);
    if (parsed != null &&
        (parsed.scheme == 'http' ||
            parsed.scheme == 'https' ||
            parsed.queryParameters.containsKey('loginToken'))) {
      final extracted =
          widget.sessionService.ssoRedirectHelper.extractLoginToken(parsed);
      if (extracted != null) return extracted;
    }
    return trimmed;
  }

  @override
  Widget build(BuildContext context) {
    final redirectUrl = widget.sessionService.getSsoRedirectUrl(
      homeserverUrl: widget.homeserver,
      idpId: _selectedIdpId,
    );

    final showTokenField =
        widget.identityProviders.isEmpty || _selectedIdpId != null;

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.security, size: 22),
          SizedBox(width: 8),
          Text('SSO / Single Sign-On'),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Authenticate via your identity provider, then provide the returned login token or callback URL.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 16),
            if (widget.identityProviders.isNotEmpty) ...[
              const Text(
                'Identity Providers:',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              ),
              const SizedBox(height: 8),
              for (final idp in widget.identityProviders)
                Builder(builder: (btnCtx) {
                  final id = idp['id'] as String?;
                  final name =
                      (idp['name'] as String?) ?? id ?? 'SSO Provider';
                  final isSelected = _selectedIdpId == id;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8.0),
                    child: OutlinedButton.icon(
                      onPressed: () => _onIdpSelected(id),
                      icon: Icon(
                        isSelected
                            ? Icons.check_circle
                            : Icons.account_circle_outlined,
                        size: 18,
                        color: isSelected
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                      label: Text(name),
                      style: OutlinedButton.styleFrom(
                        alignment: Alignment.centerLeft,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        backgroundColor: isSelected
                            ? Theme.of(context)
                                .colorScheme
                                .primaryContainer
                                .withValues(alpha: 0.3)
                            : null,
                        side: BorderSide(
                          color: isSelected
                              ? Theme.of(context).colorScheme.primary
                              : Theme.of(context).colorScheme.outline,
                          width: isSelected ? 2 : 1,
                        ),
                      ),
                    ),
                  );
                }),
              const SizedBox(height: 8),
            ],
            if (showTokenField) ...[
              const Text('1. Open authentication portal:'),
              const SizedBox(height: 4),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Theme.of(context)
                      .colorScheme
                      .surfaceContainerHighest
                      .withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: SelectableText(
                  redirectUrl,
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text('2. Paste your Login Token or callback URL:'),
              const SizedBox(height: 6),
              TextField(
                controller: _tokenController,
                focusNode: _tokenFocusNode,
                decoration: const InputDecoration(
                  hintText: 'Enter login token',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.vpn_key),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed:
              (widget.identityProviders.isNotEmpty && _selectedIdpId == null)
                  ? null
                  : () {
                      final token = _extractToken(_tokenController.text);
                      if (token.isEmpty) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Please enter a valid SSO token'),
                          ),
                        );
                        return;
                      }
                      Navigator.pop(context, token);
                    },
          child: const Text('Sign In with Token'),
        ),
      ],
    );
  }
}
