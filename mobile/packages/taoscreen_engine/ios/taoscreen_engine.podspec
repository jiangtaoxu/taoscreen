Pod::Spec.new do |s|
  s.name = 'taoscreen_engine'
  s.version = '0.0.1'
  s.summary = 'TaoScreen native remote desktop viewer'
  s.homepage = 'https://taoscreen.xujiangtao.com'
  s.license = { :file => '../LICENSE' }
  s.author = 'TaoScreen'
  s.source = { :path => '.' }
  s.source_files = 'Classes/**/*'
  s.dependency 'Flutter'
  s.dependency 'WebRTC-SDK', '150.7871.01'
  s.platform = :ios, '13.0'
  s.swift_version = '5.0'
end
