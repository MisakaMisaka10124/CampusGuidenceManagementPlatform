import 'package:material_ui/material_ui.dart';

class CampusScene extends StatelessWidget {
  final Map<String, dynamic> config;
  final ValueChanged<Map<String, dynamic>> onEvent;
  const CampusScene({super.key, required this.config, required this.onEvent});
  @override
  Widget build(BuildContext context) => ListView(
    children: [
      for (final b in config['buildings'])
        ListTile(
          leading: const Icon(Icons.location_on_outlined),
          title: Text(b['name']),
          onTap: () => onEvent({'kind': 'select', 'id': b['id']}),
        ),
    ],
  );
}
