using Xunit;

public class ClassSizesTests {
    static Account User(string name, string role, string classId = "", string perms = "") =>
        new(name, role, name, name, classId, "", "", "", 0, 0, perms);

    static State Sample() {
        var s = new State();
        s.Users.AddRange([
            User("t1", "teacher"),
            User("s1", "student", "c1"),
            User("s2", "student", "c1"),
            User("s3", "student", "c2"),
            User("s4", "student", "c3")
        ]);
        s.Courses.Add(new Course("k1", "r1", 1, 1, 2, "数学", "c1", "t1", "t1", 1, 16, 0));
        return s;
    }

    [Fact]
    public void TeacherOnlyGetsTaughtClasses() {
        var s = Sample();
        var sizes = State.ClassSizesFor(s, s.Users[0]);
        Assert.Equal(new Dictionary<string, int> { ["c1"] = 2 }, sizes);
    }

    [Fact]
    public void TeacherWithoutCoursesGetsNothing() {
        var s = Sample();
        Assert.Empty(State.ClassSizesFor(s, User("t2", "teacher")));
    }

    [Fact]
    public void AnalyticsAndAdminGetWholeSchool() {
        var s = Sample();
        Assert.Equal(3, State.ClassSizesFor(s, User("a", "admin")).Count);
        Assert.Equal(3, State.ClassSizesFor(s, User("o", "observer")).Count);
        Assert.Equal(3, State.ClassSizesFor(s, User("t3", "teacher", perms: "analytics:read")).Count);
    }

    [Fact]
    public void StudentsAndDisabledGetNothing() {
        var s = Sample();
        Assert.Empty(State.ClassSizesFor(s, s.Users[1]));
        Assert.Empty(State.ClassSizesFor(s, User("d", "disabled", perms: "analytics:read")));
        Assert.Empty(State.ClassSizesFor(s, null));
    }
}
