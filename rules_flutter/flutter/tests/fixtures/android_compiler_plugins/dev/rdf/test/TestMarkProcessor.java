package dev.rdf.test;

import java.io.IOException;
import java.io.Writer;
import java.util.Set;
import javax.annotation.processing.AbstractProcessor;
import javax.annotation.processing.RoundEnvironment;
import javax.annotation.processing.SupportedAnnotationTypes;
import javax.annotation.processing.SupportedSourceVersion;
import javax.lang.model.SourceVersion;
import javax.lang.model.element.Element;
import javax.lang.model.element.PackageElement;
import javax.lang.model.element.TypeElement;
import javax.tools.JavaFileObject;

/** Minimal kapt processor used to exercise the parcelize + kapt stub generation phase. */
@SupportedAnnotationTypes("dev.rdf.test.TestMark")
@SupportedSourceVersion(SourceVersion.RELEASE_17)
public final class TestMarkProcessor extends AbstractProcessor {
  @Override
  public boolean process(Set<? extends TypeElement> annotations, RoundEnvironment roundEnv) {
    for (TypeElement ann : annotations) {
      for (Element el : roundEnv.getElementsAnnotatedWith(ann)) {
        if (!(el instanceof TypeElement type)) continue;
        PackageElement pkg = processingEnv.getElementUtils().getPackageOf(type);
        String pkgName = pkg.getQualifiedName().toString();
        String outName = type.getSimpleName() + "Marked";
        try {
          JavaFileObject file = processingEnv.getFiler().createSourceFile(pkgName + "." + outName, type);
          try (Writer w = file.openWriter()) {
            w.write("package " + pkgName + ";\n");
            w.write("public final class " + outName + " {\n");
            w.write("  public static String marked() { return \"" + type.getSimpleName() + "\"; }\n");
            w.write("}\n");
          }
        } catch (IOException e) {
          throw new RuntimeException(e);
        }
      }
    }
    return true;
  }
}
