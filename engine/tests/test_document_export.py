"""Actual OOXML package roundtrips, scalar boundaries and atomic writes."""
import copy
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from sillage.document_export import DocumentExportError, export_document
from sillage.document_import import import_document


def units(value):
    return len(value.encode('utf-16-le')) // 2


class DocumentExportTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.path = Path(self.directory.name) / 'Élève.docx'

    def test_real_package_and_rich_unicode_roundtrip_is_deterministic(self):
        text = ' é 😀\tcœur & <x>\nTitre\nListe\n\n'
        first = text.index('\n')
        first_length = units(text[:first + 1])
        formatting = {'sourceText': text, 'spans': [
            {'start': 0, 'length': units(text[:first]), 'style': {'bold': True, 'italic': True, 'underline': True, 'strikethrough': True, 'fontFamily': 'Times New Roman', 'fontSize': 13.5, 'foregroundColor': '#246C50'}},
            {'start': first_length, 'length': 5, 'style': {'bold': False, 'italic': False, 'fontFamily': 'Arial', 'fontSize': 20}},
        ], 'paragraphs': [
            {'start': 0, 'length': first_length, 'alignment': 'justified'},
            {'start': first_length, 'length': 6, 'alignment': 'center', 'headingLevel': 2},
            {'start': first_length + 6, 'length': 6, 'listKind': 'bullet', 'listLevel': 1},
        ]}
        result = export_document(str(self.path), text, formatting)
        self.assertEqual(result['path'], str(self.path))
        self.assertEqual(result['format'], 'docx')
        first_bytes = self.path.read_bytes()
        with zipfile.ZipFile(self.path) as archive:
            self.assertIn('[Content_Types].xml', archive.namelist())
            self.assertIn('_rels/.rels', archive.namelist())
            self.assertIn('word/numbering.xml', archive.namelist())
            for name in archive.namelist():
                ET.fromstring(archive.read(name))
        restored = import_document(str(self.path))
        self.assertEqual(restored['text'], text)
        self.assertEqual(restored['formatting'], formatting)
        export_document(str(self.path), text, formatting)
        self.assertEqual(self.path.read_bytes(), first_bytes)

    def test_plain_text_empty_trailing_lines_tabs_cr_and_surrogate_scalars(self):
        for text in ['', '\n', '\n\n', '😀é\t x\r\n\n', 'x\ry']:
            with self.subTest(text=text):
                export_document(str(self.path), text)
                self.assertEqual(import_document(str(self.path))['text'], text)

    def test_newline_styles_and_nested_ordered_lists(self):
        text = 'a\nb\n'
        formatting = {'sourceText': text, 'spans': [{'start': 0, 'length': 4, 'style': {'bold': True}}], 'paragraphs': [
            {'start': 0, 'length': 2, 'listKind': 'ordered', 'listLevel': 0},
            {'start': 2, 'length': 2, 'listKind': 'ordered', 'listLevel': 2},
        ]}
        export_document(str(self.path), text, formatting)
        self.assertEqual(import_document(str(self.path))['formatting'], formatting)

    def test_style_beginning_exactly_at_paragraph_mark_is_preserved(self):
        text = 'a\nb'
        rich = {'sourceText': text, 'spans': [
            {'start': 0, 'length': 1, 'style': {'bold': True}},
            {'start': 1, 'length': 1, 'style': {'underline': True}},
        ], 'paragraphs': []}
        export_document(str(self.path), text, rich)
        self.assertEqual(import_document(str(self.path))['formatting'], rich)

    def test_paragraph_properties_follow_ooxml_schema_sequence(self):
        rich = {'sourceText': 'a\nb', 'spans': [{'start': 1, 'length': 1, 'style': {'bold': True}}], 'paragraphs': [
            {'start': 0, 'length': 2, 'headingLevel': 2, 'listKind': 'ordered', 'listLevel': 0, 'alignment': 'center'},
        ]}
        export_document(str(self.path), rich['sourceText'], rich)
        with zipfile.ZipFile(self.path) as archive:
            root = ET.fromstring(archive.read('word/document.xml'))
        ns = {'w': 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'}
        props = root.find('.//w:pPr', ns)
        self.assertEqual([node.tag.rsplit('}', 1)[-1] for node in props], ['pStyle', 'numPr', 'jc', 'rPr'])
        self.assertEqual(import_document(str(self.path))['formatting'], rich)

    def test_hostile_ranges_styles_and_stale_source_leave_destination_intact(self):
        self.path.write_bytes(b'previous valid user content')
        text = '😀é\nx'
        valid = {'sourceText': text, 'spans': [{'start': 0, 'length': 2, 'style': {'bold': True}}], 'paragraphs': []}
        candidates = [None, [], {'sourceText': '😀é\nx'}, {'sourceText': 'other'}]
        for start, length in [(-1, 2), (1, 1), (0, 1), (0, -1), (0, 1000), (True, 1)]:
            value = copy.deepcopy(valid)
            value['spans'][0].update(start=start, length=length)
            candidates.append(value)
        for style in [{'fontSize': float('nan')}, {'fontSize': 145}, {'fontSize': True}, {'bold': 1}, {'foregroundColor': 'url(https://invalid)'}, {'fontFamily': '\x00'}, {'fontFamily': 'a' * 201}]:
            value = copy.deepcopy(valid); value['spans'][0]['style'] = style; candidates.append(value)
        value = copy.deepcopy(valid); value['spans'] *= 2; candidates.append(value)
        for para in [{'start': 0, 'length': 2}, {'start': 0, 'length': 5, 'headingLevel': 7}, {'start': 0, 'length': 5, 'listLevel': -1}]:
            value = copy.deepcopy(valid); value['paragraphs'] = [para]; candidates.append(value)
        for value in candidates[1:]:
            with self.subTest(value=value), self.assertRaises(DocumentExportError):
                export_document(str(self.path), text, value)
            self.assertEqual(self.path.read_bytes(), b'previous valid user content')

    def test_invalid_paths_controls_types_and_symlink_fifo(self):
        for path in [None, '', 'relative.docx', '/tmp/other.txt', '\x00.docx', str(self.path.parent / 'missing' / 'a.docx')]:
            with self.subTest(path=path), self.assertRaises(DocumentExportError):
                export_document(path, 'texte')
        for text in [None, [], '\x00', '\x0b', '\ud800', '\ufffe']:
            with self.subTest(text=text), self.assertRaises(DocumentExportError):
                export_document(str(self.path), text)
        target = self.path.parent / 'target'
        target.write_text('intact')
        self.path.symlink_to(target)
        with self.assertRaises(DocumentExportError):
            export_document(str(self.path), 'texte')
        self.assertEqual(target.read_text(), 'intact')
        self.path.unlink(); os.mkfifo(self.path)
        with self.assertRaises(DocumentExportError):
            export_document(str(self.path), 'texte')

    def test_failed_replace_cleans_temporary_and_preserves_original(self):
        self.path.write_bytes(b'original')
        with patch('sillage.document_export.os.replace', side_effect=OSError('disk')), self.assertRaises(DocumentExportError):
            export_document(str(self.path), 'texte')
        self.assertEqual(self.path.read_bytes(), b'original')
        self.assertEqual(list(self.path.parent.glob('.sillage-docx-*')), [])

    def test_fractional_sizes_warn_and_excess_paragraphs_are_rejected(self):
        rich = {'sourceText': 'x', 'spans': [{'start': 0, 'length': 1, 'style': {'fontSize': 13.25}}], 'paragraphs': []}
        result = export_document(str(self.path), 'x', rich)
        self.assertTrue(any('demi-point' in warning for warning in result['warnings']))
        with patch('sillage.document_export.MAX_STYLES', 2), self.assertRaisesRegex(DocumentExportError, 'paragraphes'):
            export_document(str(self.path), 'a\nb\nc')

    def test_bounds_are_actionable_without_silent_truncation(self):
        with patch('sillage.document_export.MAX_REQUEST_BYTES', 20), self.assertRaisesRegex(DocumentExportError, 'extrait'):
            export_document(str(self.path), '😀' * 10)
        with patch('sillage.document_export.MAX_TEXT_CHARACTERS', 2), self.assertRaisesRegex(DocumentExportError, 'extrait'):
            export_document(str(self.path), 'abc')
