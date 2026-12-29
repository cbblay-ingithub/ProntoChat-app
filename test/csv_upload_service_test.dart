import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pronto_chat/models/firm.dart';
import 'package:pronto_chat/services/csv_upload_service.dart';

void main() {
  test('Firm defaultTrialSeatLimit is 20 for testing phase', () {
    final firm = Firm(
      firmId: 'firm_1',
      name: 'Acme Test',
      primaryColor: '#2563EB',
    );
    expect(Firm.defaultTrialSeatLimit, 20);
    expect(firm.seatLimit, 20);
  });

  group('CsvUploadService.parseCsvBytes', () {
    test('parses standard 4-column CSV and normalizes roles & emails', () {
      const raw = 'Name,Email,Department,Role\r\n'
          'Sarah Mensah,SARAH@AcmeLaw.co,Engineering,Lead\r\n'
          'David Owusu,david@acmelaw.co,Operations,\r\n';
      final rows = CsvUploadService.instance
          .parseCsvBytes(Uint8List.fromList(utf8.encode(raw)));

      expect(rows.length, 2);
      expect(rows[0]['name'], 'Sarah Mensah');
      expect(rows[0]['email'], 'sarah@acmelaw.co');
      expect(rows[0]['department'], 'Engineering');
      expect(rows[0]['role'], 'lead');

      expect(rows[1]['name'], 'David Owusu');
      expect(rows[1]['email'], 'david@acmelaw.co');
      expect(rows[1]['department'], 'Operations');
      expect(rows[1]['role'], 'employee');
    });

    test('strips UTF-8 BOM and supports semicolon delimiters', () {
      const raw = '\uFEFFFull Name;Identifier;Dept;Role\n'
          'Ama Boateng;ama@acmelaw.co;Finance;admin\n';
      final rows = CsvUploadService.instance
          .parseCsvBytes(Uint8List.fromList(utf8.encode(raw)));

      expect(rows.length, 1);
      expect(rows[0]['name'], 'Ama Boateng');
      expect(rows[0]['email'], 'ama@acmelaw.co');
      expect(rows[0]['department'], 'Finance');
      expect(rows[0]['role'], 'admin');
    });

    test('rejects duplicate email identifiers within the same CSV', () {
      const raw = 'Name,Email\n'
          'User One,dup@acmelaw.co\n'
          'User Two,DUP@acmelaw.co\n';
      expect(
        () => CsvUploadService.instance
            .parseCsvBytes(Uint8List.fromList(utf8.encode(raw))),
        throwsException,
      );
    });
  });
}
