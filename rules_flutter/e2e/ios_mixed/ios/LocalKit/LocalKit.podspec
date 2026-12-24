Pod::Spec.new do |s|
  s.name = 'LocalKit'
  s.version = '1.0.0'
  s.summary = 'A pod in a directory of the app.'
  s.homepage = 'https://example.com'
  s.license = { :type => 'BSD' }
  s.author = 'rules_flutter'
  s.source = { :path => '.' }
  s.source_files = 'Sources/**/*.{h,m,swift}'
  s.public_header_files = 'Sources/include/*.h'
  s.platform = :ios, '13.0'
  s.swift_version = '5.0'
end
