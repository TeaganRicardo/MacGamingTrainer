// Preserve the standalone corpus driver's codec <dir> interface.
switch CommandLine.arguments.count {
case 2: try saveDocument()
case 3: try saveProvider()
default: fatalError("Expected codec directory or provider directory and timestamp")
}
