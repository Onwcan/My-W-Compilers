# Templates of `mywc new`

One folder for each template, and `common` for the files that all of them get. They are compiled into `mywc`, so
`mywc new` works offline (`crates/mywc/src/new.rs` has the list). `mywc` puts the name of the project in place of
`@NAME@` and the name of its CMake target in place of `@TARGET@`.

New projects belong to the people who make them: everything here is under the
[0BSD license](LICENSE), which asks for nothing. Changes here never change projects that exist already.
