"""Generated DOCX fixtures: no Word, network, or third-party package required."""
import os
from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from sillage import document_import as module
from sillage.document_import import DocumentImportError, import_document

NS = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"


class DocumentImportTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.path = Path(self.directory.name) / "Élève.docx"

    def fixture(self, body="", *, xml=None, extras=None):
        with zipfile.ZipFile(self.path, "w", zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("word/document.xml", xml if xml is not None else f'<w:document xmlns:w="{NS}"><w:body>{body}</w:body></w:document>')
            for name, value in (extras or {}).items():
                archive.writestr(name, value)
        return str(self.path)

    def test_paragraphs_tables_whitespace_unicode_and_tracked_changes(self):
        path = self.fixture('''<w:p><w:r><w:t xml:space="preserve"> Élève é 😀 &amp; cœur </w:t><w:tab/><w:t>fin</w:t><w:br/><w:t>ligne</w:t></w:r></w:p>
        <w:p/><w:tbl><w:tr><w:tc><w:p><w:r><w:t>A</w:t></w:r></w:p><w:p><w:r><w:t>B</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>C</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
        <w:p><w:del><w:r><w:delText>supprimé</w:delText><w:t>caché</w:t></w:r></w:del><w:ins><w:r><w:t>ajouté</w:t></w:r></w:ins></w:p>''')
        result = import_document(path)
        self.assertEqual(result['text'], ' Élève é 😀 & cœur \tfin\nligne\n\nA\nB\tC\najouté')
        self.assertEqual(result['format'], 'docx')
        self.assertTrue(any('Modifications suivies' in warning for warning in result['warnings']))

    def test_properties_do_not_emit_text_and_deleted_paragraph_mark_joins(self):
        path = self.fixture('''<w:p><w:pPr><w:tabs><w:tab w:val="left" w:pos="720"/></w:tabs>
          <w:pPrChange><w:pPr><w:tabs><w:tab/></w:tabs></w:pPr></w:pPrChange>
          <w:rPr><w:del/></w:rPr></w:pPr><w:r><w:t xml:space="preserve">premier </w:t></w:r></w:p>
          <w:p><w:r><w:t>second</w:t><w:tab/><w:t>fin</w:t></w:r></w:p>''')
        result = import_document(path)
        self.assertEqual(result["text"], "premier second\tfin")
        self.assertTrue(any("Modifications suivies" in warning for warning in result["warnings"]))

    def test_deleted_final_paragraph_mark_does_not_remove_a_real_line_break(self):
        result = import_document(self.fixture('''<w:p><w:pPr><w:rPr><w:del/></w:rPr></w:pPr>
            <w:r><w:rPr><w:i/></w:rPr><w:t>é 😀</w:t><w:br/></w:r></w:p>'''))
        self.assertEqual(result['text'], 'é 😀\n')
        self.assertEqual(result['formatting']['spans'], [{'start': 0, 'length': 6, 'style': {'italic': True}}])

    def test_external_relationships_images_notes_and_macros_not_read(self):
        path = self.fixture('<w:p><w:hyperlink><w:r><w:t>lien</w:t></w:r></w:hyperlink><w:r><w:drawing/><w:footnoteReference/><w:commentReference/></w:r></w:p>', extras={
            'word/_rels/document.xml.rels': '<!DOCTYPE hostile [<!ENTITY x SYSTEM "https://example.invalid/never">]>',
            'word/vbaProject.bin': b'never executed', '../outside': 'never extracted',
        })
        result = import_document(path)
        self.assertEqual(result['text'], 'lien')
        self.assertEqual(len(result['warnings']), 5)
        self.assertFalse((self.path.parent.parent / 'outside').exists())

    def test_alternate_content_imports_only_the_supported_fallback(self):
        xml = f'''<w:document xmlns:w="{NS}"
            xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"
            xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml">
            <w:body><w:p><w:r><w:t>😀 </w:t></w:r><mc:AlternateContent>
                <mc:Choice Requires="w14"><w:r><w:t>choix étendu</w:t></w:r></mc:Choice>
                <mc:Fallback><w:r><w:rPr><w:b/></w:rPr><w:t>repli</w:t></w:r></mc:Fallback>
            </mc:AlternateContent><w:r><w:t> fin</w:t></w:r></w:p></w:body></w:document>'''
        result = import_document(self.fixture(xml=xml))
        self.assertEqual(result['text'], '😀 repli fin')
        self.assertEqual(result['formatting']['spans'], [{'start': 3, 'length': 5, 'style': {'bold': True}}])
        self.assertTrue(any('alternatif' in warning for warning in result['warnings']))
        # Unsupported alternatives without a fallback must not leak their text.
        xml = xml.replace('<mc:Fallback>', '<mc:Choice Requires="w14">').replace('</mc:Fallback>', '</mc:Choice>')
        result = import_document(self.fixture(xml=xml))
        self.assertEqual(result['text'], '😀  fin')
        self.assertTrue(any('alternatif' in warning for warning in result['warnings']))

    def test_numbering_none_does_not_invent_an_ordered_marker(self):
        result = import_document(self.fixture('''<w:p><w:pPr><w:numPr><w:numId w:val="9"/></w:numPr>
            </w:pPr><w:r><w:t>Sans marqueur</w:t></w:r></w:p>''', extras={
            'word/numbering.xml': f'''<w:numbering xmlns:w="{NS}">
                <w:abstractNum w:abstractNumId="8"><w:lvl w:ilvl="0"><w:numFmt w:val="none"/></w:lvl></w:abstractNum>
                <w:num w:numId="9"><w:abstractNumId w:val="8"/></w:num></w:numbering>''',
        }))
        self.assertEqual(result['text'], 'Sans marqueur')
        self.assertEqual(result['formatting']['paragraphs'], [])

    def test_dtd_and_entities_rejected_in_utf8_and_utf16(self):
        for encoding in ['utf-8', 'utf-16']:
            for declaration in ['<!DOCTYPE w:document>', '<!DOCTYPE w:document [<!ENTITY x "expansion">]>', '<!DOCTYPE w:document SYSTEM "file:///etc/passwd">']:
                with self.subTest(encoding=encoding, declaration=declaration):
                    xml = f'<?xml version="1.0" encoding="{encoding}"?>{declaration}<w:document xmlns:w="{NS}"><w:body/></w:document>'
                    with self.assertRaisesRegex(DocumentImportError, 'DTD'):
                        import_document(self.fixture(xml=xml.encode(encoding)))

    def test_corrupt_missing_duplicate_encrypted_and_invalid_xml(self):
        self.path.write_bytes(b'not a zip')
        with self.assertRaises(DocumentImportError):
            import_document(str(self.path))
        for xml in ['<broken', '<root/>', f'<w:document xmlns:w="{NS}"/>']:
            with self.assertRaises(DocumentImportError):
                import_document(self.fixture(xml=xml))
        with zipfile.ZipFile(self.path, 'w') as archive:
            archive.writestr('missing.xml', '')
        with self.assertRaises(DocumentImportError):
            import_document(str(self.path))
        self.fixture()
        with self.assertWarns(UserWarning):
            with zipfile.ZipFile(self.path, 'a') as archive:
                archive.writestr('word/document.xml', '')
        with self.assertRaisesRegex(DocumentImportError, 'dupliqués'):
            import_document(str(self.path))
        self.fixture()
        data = bytearray(self.path.read_bytes())
        for signature, offset in [(b'PK\x03\x04', 6), (b'PK\x01\x02', 8)]:
            index = data.index(signature) + offset
            struct.pack_into('<H', data, index, struct.unpack_from('<H', data, index)[0] | 1)
        self.path.write_bytes(data)
        with self.assertRaisesRegex(DocumentImportError, 'chiffré'):
            import_document(str(self.path))

    def test_bounds_and_depth(self):
        path = self.fixture('<w:p><w:r><w:t>123456</w:t></w:r></w:p>')
        for name, value in [('MAX_FILE_BYTES', 1), ('MAX_ENTRIES', 0), ('MAX_ARCHIVE_BYTES', 1), ('MAX_XML_BYTES', 2), ('MAX_TEXT_CHARACTERS', 5), ('MAX_ELEMENTS', 2), ('MAX_DEPTH', 3), ('MAX_RESULT_BYTES', 20)]:
            with self.subTest(limit=name), patch.object(module, name, value), self.assertRaises(DocumentImportError):
                import_document(path)
        self.fixture('<w:p>' * 130 + '</w:p>' * 130)
        with self.assertRaises(DocumentImportError):
            import_document(str(self.path))

    def test_text_limit_applies_after_final_structural_separator_removed(self):
        with patch.object(module, "MAX_TEXT_CHARACTERS", 5):
            self.assertEqual(import_document(self.fixture('<w:p><w:r><w:t>12345</w:t></w:r></w:p>'))["text"], "12345")
            with self.assertRaises(DocumentImportError):
                import_document(self.fixture('<w:p><w:r><w:t>123456</w:t></w:r></w:p>'))

    def test_real_highly_compressed_xml_is_rejected_before_parsing(self):
        path = self.fixture(xml=b'x' * (module.MAX_XML_BYTES + 1))
        self.assertLess(self.path.stat().st_size, 20_000)
        with self.assertRaisesRegex(DocumentImportError, '8 Mio'):
            import_document(path)

    def test_corrupt_compressed_member_is_actionable(self):
        self.fixture('<w:p><w:r><w:t>bonjour</w:t></w:r></w:p>')
        data = bytearray(self.path.read_bytes())
        name_length, extra_length = struct.unpack_from('<HH', data, 26)
        start = 30 + name_length + extra_length
        data[start:start + 4] = b'\xff\xff\xff\xff'
        self.path.write_bytes(data)
        with self.assertRaisesRegex(DocumentImportError, 'copie valide'):
            import_document(str(self.path))

    def test_inherited_styles_direct_resets_headings_alignment_and_numbering(self):
        path = self.fixture('<w:p><w:pPr><w:pStyle w:val="Heading2"/><w:jc w:val="center"/><w:numPr><w:ilvl w:val="1"/><w:numId w:val="9"/></w:numPr></w:pPr><w:r><w:rPr><w:i/><w:u w:val="single"/><w:strike/><w:rFonts w:ascii="Georgia"/><w:sz w:val="27"/><w:color w:val="246C50"/></w:rPr><w:t>é 😀</w:t></w:r><w:r><w:rPr><w:b w:val="0"/></w:rPr><w:t>x</w:t></w:r></w:p>', extras={
            'word/styles.xml': f'<w:styles xmlns:w="{NS}"><w:style w:styleId="Base"><w:rPr><w:b/></w:rPr></w:style><w:style w:styleId="Heading2"><w:basedOn w:val="Base"/><w:pPr><w:outlineLvl w:val="1"/></w:pPr></w:style></w:styles>',
            'word/numbering.xml': f'<w:numbering xmlns:w="{NS}"><w:abstractNum w:abstractNumId="8"><w:lvl w:ilvl="1"><w:numFmt w:val="bullet"/></w:lvl></w:abstractNum><w:num w:numId="9"><w:abstractNumId w:val="8"/></w:num></w:numbering>',
        })
        result = import_document(path)
        self.assertEqual(result['text'], 'é 😀x')
        rich = result['formatting']
        self.assertEqual(rich['sourceText'], result['text'])
        self.assertEqual(rich['spans'][0], {'start': 0, 'length': 5, 'style': {'bold': True, 'italic': True, 'underline': True, 'strikethrough': True, 'fontFamily': 'Georgia', 'fontSize': 13.5, 'foregroundColor': '#246C50'}})
        self.assertEqual(rich['spans'][1]['style']['bold'], False)
        self.assertEqual(rich['paragraphs'], [{'start': 0, 'length': 6, 'headingLevel': 2, 'alignment': 'center', 'listKind': 'bullet', 'listLevel': 1}])

    def test_secondary_styles_use_same_dtd_entity_depth_and_size_guards(self):
        for name in ['word/styles.xml', 'word/numbering.xml']:
            for encoding in ['utf-8', 'utf-16']:
                xml = f'<?xml version="1.0" encoding="{encoding}"?><!DOCTYPE root [<!ENTITY x "bad">]><root/>'
                with self.subTest(name=name, encoding=encoding), self.assertRaisesRegex(DocumentImportError, 'DTD'):
                    import_document(self.fixture(extras={name: xml.encode(encoding)}))
        with self.assertRaisesRegex(DocumentImportError, '8 Mio'):
            import_document(self.fixture(extras={'word/styles.xml': b'x' * (module.MAX_XML_BYTES + 1)}))

    def test_direct_and_inherited_resets_remove_heading_and_list_styles(self):
        path = self.fixture('''<w:p><w:pPr><w:pStyle w:val="Heading1"/>
            <w:outlineLvl w:val="9"/><w:numPr><w:numId w:val="0"/></w:numPr>
            </w:pPr><w:r><w:t>Corps</w:t></w:r></w:p>
            <w:p><w:pPr><w:pStyle w:val="Reset"/></w:pPr><w:r><w:t>Suite</w:t></w:r></w:p>''', extras={
            'word/styles.xml': f'''<w:styles xmlns:w="{NS}">
                <w:style w:styleId="Heading1"><w:pPr><w:outlineLvl w:val="0"/>
                    <w:numPr><w:numId w:val="1"/></w:numPr><w:jc w:val="center"/></w:pPr></w:style>
                <w:style w:styleId="Reset"><w:basedOn w:val="Heading1"/><w:pPr>
                    <w:outlineLvl w:val="9"/><w:numPr><w:numId w:val="0"/></w:numPr>
                </w:pPr></w:style></w:styles>''',
        })
        result = import_document(path)
        self.assertEqual(result['text'], 'Corps\nSuite')
        self.assertEqual(result['formatting']['paragraphs'], [
            {'start': 0, 'length': 6, 'alignment': 'center'},
            {'start': 6, 'length': 5, 'alignment': 'center'},
        ])

    def test_style_toggles_and_default_paragraph_style_follow_word_cascade(self):
        path = self.fixture('''<w:p><w:r><w:t>N</w:t></w:r></w:p>
            <w:p><w:pPr><w:pStyle w:val="Independent"/></w:pPr><w:r><w:t>I</w:t></w:r></w:p>
            <w:p><w:pPr><w:pStyle w:val="Twice"/></w:pPr><w:r><w:t>T</w:t></w:r></w:p>
            <w:p><w:pPr><w:pStyle w:val="DisabledToggle"/></w:pPr>
                <w:r><w:t>D</w:t></w:r>
                <w:r><w:rPr><w:rStyle w:val="Character"/></w:rPr><w:t>C</w:t></w:r>
                <w:r><w:rPr><w:b w:val="false"/><w:i w:val="false"/><w:strike w:val="false"/></w:rPr><w:t>R</w:t></w:r>
            </w:p>''', extras={
            'word/styles.xml': f'''<w:styles xmlns:w="{NS}">
                <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:rPr><w:b/></w:rPr></w:style>
                <w:style w:styleId="Independent"><w:rPr><w:i/></w:rPr></w:style>
                <w:style w:styleId="Base"><w:rPr><w:b/><w:i/><w:strike/></w:rPr></w:style>
                <w:style w:styleId="Twice"><w:basedOn w:val="Base"/><w:rPr><w:b/><w:i/><w:strike/></w:rPr></w:style>
                <w:style w:styleId="DisabledToggle"><w:basedOn w:val="Base"/>
                    <w:rPr><w:b w:val="0"/><w:i w:val="0"/><w:strike w:val="0"/></w:rPr></w:style>
                <w:style w:type="character" w:styleId="Character"><w:rPr><w:b/><w:i/><w:strike/></w:rPr></w:style>
            </w:styles>''',
        })
        result = import_document(path)
        self.assertEqual(result['text'], 'N\nI\nT\nDCR')
        def style_at(index):
            return next((span['style'] for span in result['formatting']['spans'] if span['start'] <= index < span['start'] + span['length']), {})
        self.assertTrue(style_at(0)['bold'])
        self.assertEqual(style_at(2), {'italic': True})
        for index in [4, 7, 8]:
            self.assertEqual(style_at(index), {'bold': False, 'italic': False, 'strikethrough': False})
        self.assertEqual(style_at(6), {'bold': True, 'italic': True, 'strikethrough': True})

    def test_list_level_override_keeps_the_inherited_numbering_definition(self):
        path = self.fixture('''<w:p><w:pPr><w:pStyle w:val="Base"/><w:numPr><w:ilvl w:val="1"/></w:numPr></w:pPr>
            <w:r><w:t>A</w:t></w:r></w:p><w:p><w:pPr><w:pStyle w:val="Nested"/></w:pPr>
            <w:r><w:t>B</w:t></w:r></w:p>''', extras={
            'word/styles.xml': f'''<w:styles xmlns:w="{NS}">
                <w:style w:styleId="Base"><w:pPr><w:numPr><w:numId w:val="9"/></w:numPr></w:pPr></w:style>
                <w:style w:styleId="Nested"><w:basedOn w:val="Base"/>
                    <w:pPr><w:numPr><w:ilvl w:val="2"/></w:numPr></w:pPr></w:style></w:styles>''',
            'word/numbering.xml': f'''<w:numbering xmlns:w="{NS}"><w:abstractNum w:abstractNumId="8">
                <w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/></w:lvl>
                <w:lvl w:ilvl="1"><w:numFmt w:val="decimal"/></w:lvl>
                <w:lvl w:ilvl="2"><w:numFmt w:val="bullet"/></w:lvl>
                </w:abstractNum><w:num w:numId="9"><w:abstractNumId w:val="8"/></w:num></w:numbering>''',
        })
        self.assertEqual(import_document(path)['formatting']['paragraphs'], [
            {'start': 0, 'length': 2, 'listKind': 'ordered', 'listLevel': 1},
            {'start': 2, 'length': 1, 'listKind': 'bullet', 'listLevel': 2},
        ])

    def test_empty_strict_namespace_and_nonregular_paths(self):
        xml = '<w:document xmlns:w="http://purl.oclc.org/ooxml/wordprocessingml/main"><w:body><w:p/></w:body></w:document>'
        self.assertEqual(import_document(self.fixture(xml=xml))['text'], '')
        for path in [None, '', '\x00.docx', str(self.path.with_suffix('.doc')), str(self.path.parent / 'missing.docx')]:
            with self.subTest(path=path), self.assertRaises(DocumentImportError):
                import_document(path)
        fifo = self.path.parent / 'pipe.docx'
        os.mkfifo(fifo)
        with self.assertRaises(DocumentImportError):
            import_document(str(fifo))


if __name__ == '__main__':
    unittest.main()
