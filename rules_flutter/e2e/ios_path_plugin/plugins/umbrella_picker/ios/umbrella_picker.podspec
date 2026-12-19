#
# A plugin of the app's own workspace with file_picker's layout (file_picker 11): Objective-C only,
# and a module map of its own, `framework module`, that names an umbrella header of its own beside it.
# Xcode builds the pod as a framework and finds that header in the framework's Headers directory.
#
Pod::Spec.new do |s|
  s.name                = 'umbrella_picker'
  s.version             = '0.0.1'
  s.summary             = 'A plugin of the workspace, for the e2e test ios_path_plugin.'
  s.description         = <<-DESC
A plugin of the workspace, for the e2e test ios_path_plugin.
                       DESC
  s.homepage            = 'http://example.com'
  s.license             = { :file => '../LICENSE' }
  s.author              = { 'rules_flutter' => 'noreply@example.com' }
  s.source              = { :path => '.' }
  s.source_files        = 'umbrella_picker/Sources/**/*.{m,h}'
  s.public_header_files = 'umbrella_picker/Sources/umbrella_picker/include/**/*.h'
  s.module_map          = 'umbrella_picker/Sources/umbrella_picker/include/umbrella_picker.modulemap'
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'
end
