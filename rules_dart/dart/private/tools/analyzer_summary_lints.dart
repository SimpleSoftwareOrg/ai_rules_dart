// Registers every lint rule `analyzer_summary` checks projects against.
//
// The vendored SDK lints (`package:linter/src/rules.dart`) plus the wave-1
// project rules (`package:rules_dart_project_lints`). A `file:` library (no
// `package_name`), so the analyzer's own implementation imports below stay an
// internal detail of this tool rather than a public API surface.
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/src/lint/registry.dart';
import 'package:analyzer/src/summary/package_bundle_reader.dart';
import 'package:analyzer/utilities/extensions/uri.dart';
import 'package:linter/src/rules.dart';
import 'package:linter/src/rules/prefer_relative_imports.dart';
import 'package:rules_dart_project_lints/rules_dart_project_lints.dart';

/// Registers the vendored SDK lint rules and the wave-1 project lint rules.
void registerAllLintRules() {
  registerLintRules();
  Registry.ruleRegistry.registerLintRule(_PreferRelativeImports());
  rulesDartProjectLints().forEach(Registry.ruleRegistry.registerLintRule);
}

/// `prefer_relative_imports`, also for a library that comes from a summary.
///
/// The SDK's rule asks whether the imported file's path lies under the
/// package's root. A library read from a summary has no path, so the rule is
/// silent about it. One target of a package split over several reads the
/// others' libraries from their summaries (`//dart:analyzer_split_summaries`),
/// and an import of one by `package:` URI is as much a finding as an import of
/// a staged file.
class _PreferRelativeImports extends PreferRelativeImports {
  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    super.registerNodeProcessors(registry, context);
    final Uri? uri = context.libraryElement?.uri;
    if (uri == null || !context.isInLibDir) return;
    registry.addImportDirective(this, _SummaryImportVisitor(this, uri));
  }
}

/// Reports `package:` imports of the summarized libraries of one's own package.
class _SummaryImportVisitor extends SimpleAstVisitor<void> {
  _SummaryImportVisitor(this.rule, this.uri);

  final PreferRelativeImports rule;

  /// The URI of the importing library.
  final Uri uri;

  @override
  void visitImportDirective(ImportDirective node) {
    if (node.libraryImport?.uri
        case DirectiveUriWithSource(
          :final Uri relativeUri,
          source: InSummarySource(),
        )
        when relativeUri.isScheme('package') &&
            relativeUri.isSamePackageAs(uri)) {
      rule.reportAtNode(node.uri);
    }
  }
}
