// GENERATED CODE EDIT WITH CAUTION
// THIS FILE **WILL NOT** BE REGENERATED
// This file should be version controlled and can be manually edited.
part of 'schema.g.dart';

// While migrations are intelligently created, the difference between some commands, such as
// DropTable vs. RenameTable, cannot be determined. For this reason, please review migrations after
// they are created to ensure the correct inference was made.

// The migration version must **always** mirror the file name

const List<MigrationCommand> _migration_20261202090000_up = [
  InsertColumn('purchase_code_skipped', Column.boolean, onTable: 'ITransaction')
];

const List<MigrationCommand> _migration_20261202090000_down = [
  DropColumn('purchase_code_skipped', onTable: 'ITransaction')
];

//
// DO NOT EDIT BELOW THIS LINE
//

@Migratable(
  version: '20261202090000',
  up: _migration_20261202090000_up,
  down: _migration_20261202090000_down,
)
class Migration20261202090000 extends Migration {
  const Migration20261202090000()
      : super(
          version: 20261202090000,
          up: _migration_20261202090000_up,
          down: _migration_20261202090000_down,
        );
}
