import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/sync_status_provider.dart';
import 'package:promt/core/theme/theme_viewmodel.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/notifications/presentation/viewmodels/notification_viewmodel.dart';
import 'package:promt/features/settings/presentation/views/settings_screen.dart';

class _NavItem {
  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final String route;
  final String section;

  const _NavItem({
    required this.label,
    required this.icon,
    required this.selectedIcon,
    required this.route,
    required this.section,
  });
}

/// Shell persistente SaaS Limpo com sidebar lateral fixa recolhível (desktop)
/// e navegação inferior limpa (telas estreitas).
class AppShell extends ConsumerStatefulWidget {
  final Widget child;
  final String location;

  const AppShell({
    super.key,
    required this.child,
    required this.location,
  });

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  bool _collapsed = false;
  RealtimeService? _attachedRealtime;

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (!mounted) return;
      _attachArrivalListener(ref.read(realtimeServiceProvider));
    });
  }

  @override
  void dispose() {
    _attachedRealtime?.off('PatientArrived', _onPatientArrived);
    _attachedRealtime = null;
    super.dispose();
  }

  void _onPatientArrived(List<Object?>? args) {
    if (!mounted) return;
    if (!ref.read(pushNotificationsPrefProvider)) return;
    final payload = (args != null && args.isNotEmpty && args.first is Map)
        ? Map<String, dynamic>.from(args.first as Map)
        : const <String, dynamic>{};
    final rawPatient = (payload['patientName'] ?? '').toString().trim();
    final clinicName = (payload['clinicName'] ?? 'Clínica').toString().trim();
    final studentName = (payload['studentName'] ?? '').toString().trim();
    final suffix = studentName.isNotEmpty ? ' • Dupla/Aluno: $studentName' : '';
    final arrivalMsg = rawPatient.isNotEmpty
        ? 'Recepção: $rawPatient chegou para $clinicName$suffix'
        : 'Recepção: Paciente chegou para $clinicName$suffix';
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: Theme.of(context).colorScheme.primary,
        duration: const Duration(seconds: 6),
        content: Row(
          children: [
            const Icon(Icons.hail_rounded, color: Colors.white),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                arrivalMsg,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _attachArrivalListener(RealtimeService realtime) {
    if (identical(_attachedRealtime, realtime)) return;
    _attachedRealtime?.off('PatientArrived', _onPatientArrived);
    _attachedRealtime = realtime;
    realtime.on('PatientArrived', _onPatientArrived);
  }

  List<_NavItem> _itemsForRole(UserRole? role) {
    final isAdminOrCoord =
        role == UserRole.admin || role == UserRole.coordenador;
    final isSupervisor = isAdminOrCoord || role == UserRole.professor;

    return [
      const _NavItem(
        label: 'Início',
        icon: Icons.dashboard_outlined,
        selectedIcon: Icons.dashboard_rounded,
        route: '/dashboard',
        section: 'PRINCIPAL',
      ),
      const _NavItem(
        label: 'Agenda Clínica',
        icon: Icons.calendar_today_outlined,
        selectedIcon: Icons.calendar_today_rounded,
        route: '/dashboard/agenda',
        section: 'PRINCIPAL',
      ),
      const _NavItem(
        label: 'Pacientes',
        icon: Icons.people_outline_rounded,
        selectedIcon: Icons.people_rounded,
        route: '/dashboard/patients',
        section: 'PRINCIPAL',
      ),
      if (role?.canEditClinicalSheets == true)
        const _NavItem(
          label: 'Acadêmico',
          icon: Icons.school_outlined,
          selectedIcon: Icons.school_rounded,
          route: '/dashboard/academic',
          section: 'GESTÃO',
        ),
      if (isSupervisor) ...[
        const _NavItem(
          label: 'Assinaturas',
          icon: Icons.draw_outlined,
          selectedIcon: Icons.draw_rounded,
          route: '/dashboard/pending-approvals',
          section: 'GESTÃO',
        ),
        const _NavItem(
          label: 'Relatórios',
          icon: Icons.bar_chart_outlined,
          selectedIcon: Icons.bar_chart_rounded,
          route: '/dashboard/reports',
          section: 'GESTÃO',
        ),
      ],
      if (isAdminOrCoord) ...[
        const _NavItem(
          label: 'Clínicas',
          icon: Icons.local_hospital_outlined,
          selectedIcon: Icons.local_hospital_rounded,
          route: '/dashboard/clinics',
          section: 'GESTÃO',
        ),
        const _NavItem(
          label: 'Usuários',
          icon: Icons.manage_accounts_outlined,
          selectedIcon: Icons.manage_accounts_rounded,
          route: '/dashboard/users',
          section: 'GESTÃO',
        ),
      ],
      if (role == UserRole.admin)
        const _NavItem(
          label: 'Auditoria',
          icon: Icons.security_outlined,
          selectedIcon: Icons.security_rounded,
          route: '/dashboard/audit-logs',
          section: 'GESTÃO',
        ),
      const _NavItem(
        label: 'Notificações',
        icon: Icons.notifications_none_rounded,
        selectedIcon: Icons.notifications_rounded,
        route: '/dashboard/notifications',
        section: 'SISTEMA',
      ),
      const _NavItem(
        label: 'Configurações',
        icon: Icons.settings_outlined,
        selectedIcon: Icons.settings_rounded,
        route: '/dashboard/settings',
        section: 'SISTEMA',
      ),
    ];
  }

  bool _isSelected(String route) {
    final loc = widget.location;
    if (route == '/dashboard') {
      return loc == '/dashboard' || loc == '/dashboard/';
    }
    return loc == route || loc.startsWith('$route/');
  }

  bool _isTopLevelMobileRoute() {
    const topRoutes = {
      '/dashboard',
      '/dashboard/agenda',
      '/dashboard/patients',
      '/dashboard/academic',
      '/dashboard/pending-approvals',
      '/dashboard/reports',
      '/dashboard/clinics',
      '/dashboard/users',
      '/dashboard/notifications',
      '/dashboard/settings',
      '/dashboard/audit-logs',
    };
    return topRoutes.contains(widget.location);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(syncCoordinatorProvider);
    ref.listen<RealtimeService>(realtimeServiceProvider, (_, next) {
      _attachArrivalListener(next);
    });
    final authState = ref.watch(authViewModelProvider);
    final user = authState.user;
    final unreadNotifications = ref.watch(unreadNotificationsCountProvider);
    final items = _itemsForRole(user?.role);
    final isDesktop = MediaQuery.of(context).size.width > 900;

    if (isDesktop) {
      return Material(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: Row(
          children: [
            _buildDesktopSidebar(context, user, items, unreadNotifications),
            Expanded(child: widget.child),
          ],
        ),
      );
    }

    if (!_isTopLevelMobileRoute()) {
      return widget.child;
    }

    final primaryMobileItems = items.take(3).toList();
    final overflowItems = items.skip(3).toList();
    int selectedIdx = primaryMobileItems.indexWhere((i) => _isSelected(i.route));
    final bool isOverflowActive =
        selectedIdx == -1 && overflowItems.any((i) => _isSelected(i.route));
    if (isOverflowActive) {
      selectedIdx = primaryMobileItems.length;
    } else if (selectedIdx == -1) {
      selectedIdx = 0;
    }

    return Scaffold(
      body: widget.child,
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
          ),
        ),
        child: NavigationBar(
          selectedIndex: selectedIdx,
          onDestinationSelected: (index) {
            if (index < primaryMobileItems.length) {
              context.go(primaryMobileItems[index].route);
            } else {
              _showMobileMoreSheet(context, user, overflowItems, unreadNotifications);
            }
          },
          destinations: [
            ...primaryMobileItems.map(
              (item) => NavigationDestination(
                icon: Icon(item.icon),
                selectedIcon: Icon(item.selectedIcon),
                label: item.label == 'Agenda Clínica' ? 'Agenda' : item.label,
              ),
            ),
            if (overflowItems.isNotEmpty)
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: unreadNotifications > 0,
                  label: Text('$unreadNotifications'),
                  child: const Icon(Icons.apps_rounded),
                ),
                selectedIcon: Badge(
                  isLabelVisible: unreadNotifications > 0,
                  label: Text('$unreadNotifications'),
                  child: const Icon(Icons.apps_rounded),
                ),
                label: 'Mais',
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopSidebar(
    BuildContext context,
    User? user,
    List<_NavItem> items,
    int unreadNotifications,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final sidebarWidth = _collapsed ? 74.0 : 236.0;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      width: sidebarWidth,
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(right: BorderSide(color: cs.outlineVariant, width: 1)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isCompact = _collapsed || constraints.maxWidth < 160;
          String? lastSection;

          return Column(
            children: [
              // Cabeçalho da marca alinhado com a altura de 58px do AppBar
              Container(
                height: 58,
                padding: EdgeInsets.symmetric(horizontal: isCompact ? 12 : 16),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: cs.outlineVariant, width: 1),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: isCompact
                      ? MainAxisAlignment.center
                      : MainAxisAlignment.spaceBetween,
                  children: [
                    if (!isCompact) ...[
                      Expanded(
                        child: InkWell(
                          onTap: () => context.go('/dashboard'),
                          borderRadius: BorderRadius.circular(10),
                          child: Row(
                            children: [
                              Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                  color: cs.primary,
                                  borderRadius: BorderRadius.circular(9),
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  'S',
                                  style: TextStyle(
                                    color: cs.onPrimary,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 16,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'SIGOdonto',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: cs.onSurface,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 14.5,
                                        letterSpacing: -0.2,
                                      ),
                                    ),
                                    Text(
                                      'Clínica Escola UFMA',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: cs.onSurfaceVariant,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Recolher menu lateral',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          Icons.chevron_left_rounded,
                          size: 20,
                          color: cs.onSurfaceVariant,
                        ),
                        onPressed: () => setState(() => _collapsed = true),
                      ),
                    ] else
                      Tooltip(
                        message: 'Expandir menu lateral',
                        child: InkWell(
                          onTap: () => setState(() => _collapsed = false),
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: cs.primary,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              'S',
                              style: TextStyle(
                                color: cs.onPrimary,
                                fontWeight: FontWeight.w900,
                                fontSize: 16,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),

              // Itens de navegação
              Expanded(
                child: ListView(
                  padding: EdgeInsets.symmetric(
                    horizontal: isCompact ? 10 : 12,
                    vertical: 12,
                  ),
                  children: () {
                    final children = <Widget>[];
                    if (isCompact) {
                      children.add(
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: IconButton(
                            tooltip: 'Expandir menu lateral',
                            icon: Icon(
                              Icons.chevron_right_rounded,
                              color: cs.onSurfaceVariant,
                            ),
                            onPressed: () => setState(() => _collapsed = false),
                          ),
                        ),
                      );
                    }
                    for (final item in items) {
                      if (!isCompact && item.section != lastSection) {
                        if (lastSection != null) {
                          children.add(const SizedBox(height: 12));
                        }
                        children.add(
                          Padding(
                            padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
                            child: Text(
                              item.section,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.0,
                                color: cs.onSurfaceVariant.withValues(alpha: 0.78),
                              ),
                            ),
                          ),
                        );
                      }
                      lastSection = item.section;
                      final active = _isSelected(item.route);
                      final badgeCount = item.route == '/dashboard/notifications'
                          ? unreadNotifications
                          : 0;
                      children.add(
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: _SidebarTile(
                            item: item,
                            active: active,
                            collapsed: isCompact,
                            badgeCount: badgeCount,
                            onTap: () => context.go(item.route),
                          ),
                        ),
                      );
                    }
                    return children;
                  }(),
                ),
              ),

              // Rodapé da sidebar: alternador de tema + perfil do usuário
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: isCompact ? 10 : 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(color: cs.outlineVariant, width: 1),
                  ),
                ),
                child: Column(
                  children: [
                    Tooltip(
                      message: isDark
                          ? 'Alternar para Modo Claro'
                          : 'Alternar para Modo Escuro',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => ref
                            .read(themeViewModelProvider.notifier)
                            .toggleLightDark(theme.brightness),
                        child: Container(
                          height: 38,
                          padding: EdgeInsets.symmetric(
                            horizontal: isCompact ? 0 : 10,
                          ),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHigh,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: cs.outlineVariant),
                          ),
                          child: Row(
                            mainAxisAlignment: isCompact
                                ? MainAxisAlignment.center
                                : MainAxisAlignment.start,
                            children: [
                              Icon(
                                isDark
                                    ? Icons.light_mode_outlined
                                    : Icons.dark_mode_outlined,
                                size: 18,
                                color: cs.primary,
                              ),
                              if (!isCompact) ...[
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    isDark ? 'Modo Claro' : 'Modo Escuro',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: cs.onSurface,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (isCompact)
                      Column(
                        children: [
                          Tooltip(
                            message:
                                '${user?.name ?? "Usuário"} (${user?.role.displayName ?? "Perfil"})',
                            child: CircleAvatar(
                              radius: 17,
                              backgroundColor: cs.primaryContainer,
                              child: Text(
                                (user?.name.trim().isNotEmpty ?? false)
                                    ? user!.name.trim()[0].toUpperCase()
                                    : 'U',
                                style: TextStyle(
                                  color: cs.onPrimaryContainer,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          IconButton(
                            tooltip: 'Sair / Trocar usuário',
                            visualDensity: VisualDensity.compact,
                            icon: Icon(
                              Icons.logout_rounded,
                              size: 18,
                              color: cs.error,
                            ),
                            onPressed: () =>
                                ref.read(authViewModelProvider.notifier).logout(),
                          ),
                        ],
                      )
                    else
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: cs.surfaceContainer,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: cs.outlineVariant),
                        ),
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 16,
                              backgroundColor: cs.primaryContainer,
                              child: Text(
                                (user?.name.trim().isNotEmpty ?? false)
                                    ? user!.name.trim()[0].toUpperCase()
                                    : 'U',
                                style: TextStyle(
                                  color: cs.onPrimaryContainer,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    user?.name ?? 'Usuário',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: cs.onSurface,
                                    ),
                                  ),
                                  Text(
                                    user?.role.displayName ?? 'Perfil',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: 'Sair / Trocar usuário',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 30,
                                minHeight: 30,
                              ),
                              icon: Icon(
                                Icons.logout_rounded,
                                size: 18,
                                color: cs.error,
                              ),
                              onPressed: () =>
                                  ref.read(authViewModelProvider.notifier).logout(),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showMobileMoreSheet(
    BuildContext context,
    User? user,
    List<_NavItem> overflowItems,
    int unreadNotifications,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetCtx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(sheetCtx).size.height * 0.85,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: cs.outlineVariant,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                ...overflowItems.map((item) {
                  final active = _isSelected(item.route);
                  final itemBadge = item.route == '/dashboard/notifications'
                      ? unreadNotifications
                      : 0;
                  return ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    tileColor: active
                        ? cs.primary.withValues(alpha: 0.14)
                        : null,
                    leading: Badge(
                      isLabelVisible: itemBadge > 0,
                      label: Text('$itemBadge'),
                      child: Icon(
                        active ? item.selectedIcon : item.icon,
                        color: active ? cs.primary : cs.onSurfaceVariant,
                      ),
                    ),
                    title: Text(
                      item.label,
                      style: TextStyle(
                        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                        color: active ? cs.primary : cs.onSurface,
                      ),
                    ),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      context.go(item.route);
                    },
                  );
                }),
                const Divider(height: 16),
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  leading: Icon(
                    isDark
                        ? Icons.light_mode_outlined
                        : Icons.dark_mode_outlined,
                    color: cs.primary,
                  ),
                  title: Text(
                    isDark ? 'Alternar para Modo Claro' : 'Alternar para Modo Escuro',
                  ),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    ref
                        .read(themeViewModelProvider.notifier)
                        .toggleLightDark(theme.brightness);
                  },
                ),
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  leading: Icon(Icons.logout_rounded, color: cs.error),
                  title: Text(
                    () {
                      final trimmed = user?.name.trim() ?? '';
                      final first = trimmed.isNotEmpty
                          ? trimmed.split(RegExp(r'\s+')).first
                          : 'Usuário';
                      return 'Sair ($first)';
                    }(),
                    style: TextStyle(color: cs.error, fontWeight: FontWeight.w600),
                  ),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    ref.read(authViewModelProvider.notifier).logout();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarTile extends StatelessWidget {
  final _NavItem item;
  final bool active;
  final bool collapsed;
  final int badgeCount;
  final VoidCallback onTap;

  const _SidebarTile({
    required this.item,
    required this.active,
    required this.collapsed,
    this.badgeCount = 0,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bgColor = active
        ? cs.primary.withValues(alpha: 0.15)
        : Colors.transparent;
    final fgColor = active ? cs.primary : cs.onSurfaceVariant;

    final iconWidget = Icon(
      active ? item.selectedIcon : item.icon,
      size: 19,
      color: fgColor,
    );

    final tile = Material(
      color: bgColor,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          height: 40,
          padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 12),
          alignment: collapsed ? Alignment.center : Alignment.centerLeft,
          child: Row(
            mainAxisAlignment:
                collapsed ? MainAxisAlignment.center : MainAxisAlignment.start,
            children: [
              if (collapsed)
                Badge(
                  isLabelVisible: badgeCount > 0,
                  label: Text('$badgeCount'),
                  child: iconWidget,
                )
              else
                iconWidget,
              if (!collapsed) ...[
                const SizedBox(width: 11),
                Expanded(
                  child: Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                      color: active ? cs.primary : cs.onSurface,
                    ),
                  ),
                ),
                if (badgeCount > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: cs.error,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      badgeCount > 99 ? '99+' : '$badgeCount',
                      style: TextStyle(
                        color: cs.onError,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );

    if (collapsed) {
      return Tooltip(message: item.label, child: tile);
    }
    return tile;
  }
}
