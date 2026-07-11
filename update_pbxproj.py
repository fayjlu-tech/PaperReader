#!/usr/bin/env python3
import re

with open('PaperReader.xcodeproj/project.pbxproj', 'r') as f:
    content = f.read()

# 1. Add PBXFileReference entries for AIReaderView.swift and FreeTrialManager.swift
# Insert before FFC94F53BDE54FE52A5ECF81 /* PaywallView.swift */
file_ref_additions = """\t\tA1B2C3D4E5F60718293A4B5D /* FreeTrialManager.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = FreeTrialManager.swift; sourceTree = "<group>"; };
\t\tD7E8F9A0B1C2D3E4F5A6B7C8 /* AIReaderView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AIReaderView.swift; sourceTree = "<group>"; };
\t\tFFC94F53BDE54FE52A5ECF81 /* PaywallView.swift */"""

content = content.replace(
    '\t\tFFC94F53BDE54FE52A5ECF81 /* PaywallView.swift */',
    file_ref_additions
)

# 2. Add PBXBuildFile entries
build_file_additions = """\t\tA1B2C3D4E5F60718293A4B5C /* AIReaderView.swift in Sources */ = {isa = PBXBuildFile; fileRef = D7E8F9A0B1C2D3E4F5A6B7C8 /* AIReaderView.swift */; };
\t\tD8E9F0A1B2C3D4E5F6A7B8C9 /* FreeTrialManager.swift in Sources */ = {isa = PBXBuildFile; fileRef = A1B2C3D4E5F60718293A4B5D /* FreeTrialManager.swift */; };
\t\tED2BCEFE870A072F705C03F7 /* PDFReflowEngineTests.swift in Sources */"""

content = content.replace(
    '\t\tED2BCEFE870A072F705C03F7 /* PDFReflowEngineTests.swift in Sources */',
    build_file_additions
)

# 3. Add to Views group (after PDFViewerView.swift)
views_group_addition = """\t\t\t23E0B0EED6302AC355031F8A /* PDFViewerView.swift */,
\t\t\tD7E8F9A0B1C2D3E4F5A6B7C8 /* AIReaderView.swift */,
\t\t\t2463508E524E3D2944C6EED8 /* SettingsView.swift */,"""

content = content.replace(
    '\t\t\t23E0B0EED6302AC355031F8A /* PDFViewerView.swift */,\n\t\t\t2463508E524E3D2944C6EED8 /* SettingsView.swift */,',
    views_group_addition
)

# 4. Add to Services group (after PDFReflowEngine.swift)
services_group_addition = """\t\t\t4A47BB866F6FD440E97E6AA7 /* PDFReflowEngine.swift */,
\t\t\tA1B2C3D4E5F60718293A4B5D /* FreeTrialManager.swift */,
\t\t\t49FC863131FFD65CFE86D335 /* SubscriptionManager.swift */,"""

content = content.replace(
    '\t\t\t4A47BB866F6FD440E97E6AA7 /* PDFReflowEngine.swift */,\n\t\t\t49FC863131FFD65CFE86D335 /* SubscriptionManager.swift */,',
    services_group_addition
)

# 5. Add to PBXSourcesBuildPhase (after PDFReflowEngine.swift)
sources_phase_addition = """\t\t\tF9447A5DA0E9ABD353273C31 /* PDFReflowEngine.swift in Sources */,
\t\t\tA1B2C3D4E5F60718293A4B5C /* AIReaderView.swift in Sources */,
\t\t\tD8E9F0A1B2C3D4E5F6A7B8C9 /* FreeTrialManager.swift in Sources */,
\t\t\tA753C5B2822A3FFDA8099485 /* PDFViewerView.swift in Sources */,"""

content = content.replace(
    '\t\t\tF9447A5DA0E9ABD353273C31 /* PDFReflowEngine.swift in Sources */,\n\t\t\tA753C5B2822A3FFDA8099485 /* PDFViewerView.swift in Sources */,',
    sources_phase_addition
)

with open('PaperReader.xcodeproj/project.pbxproj', 'w') as f:
    f.write(content)

print("Done! Added AIReaderView.swift and FreeTrialManager.swift to project.")
