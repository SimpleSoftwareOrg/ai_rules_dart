Pod::Spec.new do |s|
  s.name = 'refused_plugin'
  s.version = '0.0.1'
  s.summary = 'Refused podspec fixture'
  s.source_files = 'Classes/**/*'
  s.resources = 'Storyboards/**/*.storyboard'
  s.dependency 'Flutter'
end
